# frozen_string_literal: true

# Runs the G5' tasks (PROTOCOL.md) through Claude Code (claude -p) or Codex (codex exec), with or without the RAX
# plugin, and appends one JSON line per run to results/<label>.jsonl. Usage, from the repository root:
#   ruby experiments/g5p/run.rb claude|codex plain|rax|rax-noskill|rax-onecall LABEL MODEL REPEATS [task ids...]
# MODEL "-" leaves Codex on its default model. Codex only: rax-noskill adds the server without the plugin (no skill);
# rax-onecall runs a copy of RAX whose server instructions ask for the whole task in one ruby call. rax-shell has no MCP
# server: `rax setup codex` writes the rule that lets `rax ruby` run and the AGENTS.md lines (D-0026). rax-code is
# rax-shell once the guide names the guest's Code queries (Prism), to keep its runs apart.
# Task ids s1 and s2 (structure.rb) run only when named.

require "json"
require "open3"
require "tmpdir"
require "fileutils"
require_relative "tasks"
require_relative "structure"
require_relative "../../agents/lib/rax/setup"

module G5P
  REPO = File.expand_path("../..", __dir__)
  TIMEOUT = 1800
  BUDGET_USD = Float(ENV.fetch("G5P_BUDGET_USD", "30"))
  CLAUDE_TOOLS = %w[Read Write Edit Glob Grep Bash].freeze
  CLAUDE_RAX_TOOLS = %w[mcp__plugin_rax_rax__ruby mcp__plugin_rax_rax__ruby_undo].freeze
  # The person's own MCP servers are hidden (--strict-mcp-config would also drop the plugin's server).
  DISALLOWED_MCP = ENV.fetch("G5P_DISALLOWED_MCP", "")

  def self.materialize(project, files)
    files.each do |rel, text|
      path = File.join(project, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, text)
    end
  end

  def self.read_project(project)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: project).reject { _1 == ".git" || _1.start_with?(".git/") }
       .select { File.file?(File.join(project, _1)) && !File.symlink?(File.join(project, _1)) }
       .to_h { [_1, File.binread(File.join(project, _1)).force_encoding("UTF-8")] }
  end

  def self.claude(arm, model, prompt, _root)
    tools = CLAUDE_TOOLS + (arm == "rax" ? CLAUDE_RAX_TOOLS : [])
    settings = { "autoMemoryEnabled" => false, "disableClaudeAiConnectors" => true }
    # rax-shell: what `rax setup claude` writes, the settings here and its CLAUDE.md lines as system prompt (D-0026).
    Rax::Setup.claude_settings!(settings) if %w[rax-shell rax-code].include?(arm)
    cmd = ["claude", "-p", prompt, "--output-format", "stream-json", "--verbose", "--model", model,
           "--setting-sources", "project",
           "--no-session-persistence", "--settings", JSON.generate(settings),
           "--allowedTools", tools.join(",")]
    # Without a value the flag would take the next argument, and the tools meant to be allowed would be disallowed.
    cmd += ["--disallowedTools", DISALLOWED_MCP] unless DISALLOWED_MCP.empty?
    cmd += ["--plugin-dir", REPO] if arm == "rax"
    cmd += ["--append-system-prompt", guide(arm)] if %w[rax-shell rax-code].include?(arm)
    cmd.reject(&:empty?)
  end

  # The guide that `rax setup` writes; rax-shell runs without its sentence on the guest's Code queries.
  CODE_SENTENCE = / For Ruby code, `Code` answers.*?and nothing\s+else\./m

  def self.guide(arm)
    return Rax::Setup::GUIDE if arm == "rax-code"

    Rax::Setup::GUIDE.sub(CODE_SENTENCE, "").tap { raise "the guide changed" if _1 == Rax::Setup::GUIDE }
  end

  # A Codex home per run: the person's login, no config, hooks, skills or MCP servers of theirs; in the rax arm the
  # plugin is installed and the server added as README says, with approval off (codex exec cannot ask).
  ONECALL_FROM = "do the work in Ruby and bring back only the result."
  ONECALL_TO = "do the whole task in one ruby call when you can, as you would write one shell script, and bring " \
               "back only the result."

  # A copy of RAX whose server instructions ask for one ruby call per task (arm rax-onecall).
  def self.onecall_repo(root)
    copy = File.join(root, "rax-onecall")
    FileUtils.mkdir_p(copy)
    %w[bin core skills .codex-plugin .agents .claude-plugin .ruby-version].each do |entry|
      FileUtils.cp_r(File.join(REPO, entry), copy) if File.exist?(File.join(REPO, entry))
    end
    mcp = File.join(copy, "core", "lib", "rax", "mcp.rb")
    text = File.read(mcp)
    raise "the instructions changed: #{ONECALL_FROM}" unless text.include?(ONECALL_FROM)

    File.write(mcp, text.sub(ONECALL_FROM, ONECALL_TO))
    copy
  end

  def self.codex_home(arm, root)
    home = File.join(root, "codex-home")
    FileUtils.mkdir_p(home)
    FileUtils.cp(File.expand_path("~/.codex/auth.json"), home)
    File.chmod(0o600, File.join(home, "auth.json"))
    if %w[rax-shell rax-code].include?(arm)
      system({ "CODEX_HOME" => home }, File.join(REPO, "bin", "rax"), "setup", "codex", out: File::NULL, exception: true)
    elsif arm.start_with?("rax")
      env = { "CODEX_HOME" => home }
      repo = arm == "rax-onecall" ? onecall_repo(root) : REPO
      unless arm == "rax-noskill"
        system(env, "codex", "plugin", "marketplace", "add", repo, out: File::NULL, err: File::NULL, exception: true)
        system(env, "codex", "plugin", "add", "rax@rax", out: File::NULL, err: File::NULL, exception: true)
      end
      File.write(File.join(home, "config.toml"), <<~TOML, mode: "a")
        [mcp_servers.rax]
        command = #{File.join(repo, 'bin', 'rax').inspect}
        args = ["mcp"]
        default_tools_approval_mode = "approve"
        env = { RAX_HOME = #{File.join(root, 'rax-home').inspect} }
      TOML
    end
    home
  end

  def self.codex(_arm, model, prompt, _root)
    cmd = %w[codex exec --json --ephemeral --skip-git-repo-check --sandbox workspace-write]
    cmd += ["--model", model] unless model == "-"
    cmd + [prompt]
  end

  # Both print JSONL events: Claude Code's result event carries the usage, Codex's turn.completed events do.
  def self.parse(tool, out, err)
    if tool == "claude"
      events = out.each_line.filter_map { JSON.parse(_1) rescue nil }
      r = events.find { _1["type"] == "result" } or raise JSON::ParserError
      steps = events.flat_map { claude_steps(_1) }
      u = r["usage"].is_a?(Hash) ? r["usage"] : {}
      { answer: r["result"].to_s, is_error: r["is_error"], turns: r["num_turns"], cost_usd: r["total_cost_usd"],
        input: u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i,
        cached: u["cache_read_input_tokens"].to_i, output: u["output_tokens"].to_i,
        ruby_calls: steps.count { _1.match?(/\ABash: .*\brax (ruby|undo)\b/m) }, steps:, calls: claude_calls(events) }
    else
      events = out.each_line.filter_map { JSON.parse(_1) rescue nil }
      usage = events.select { _1["type"] == "turn.completed" }.map { _1["usage"] || {} }
      items = events.select { _1["type"] == "item.completed" }.map { _1["item"] || {} }
      { answer: items.select { _1["type"] == "agent_message" }.map { _1["text"].to_s }.last.to_s,
        is_error: events.any? { %w[turn.failed error].include?(_1["type"]) },
        error: events.select { _1["type"] == "error" }.map { _1["message"].to_s }.last, turns: items.count { _1["type"] != "agent_message" },
        cost_usd: nil, input: usage.sum { _1["input_tokens"].to_i }, cached: usage.sum { _1["cached_input_tokens"].to_i },
        output: usage.sum { _1["output_tokens"].to_i },
        ruby_calls: items.count do
          (_1["type"] == "mcp_tool_call" && _1["server"].to_s == "rax") ||
            (_1["type"] == "command_execution" && _1["command"].to_s.match?(/\brax (ruby|undo)\b/))
        end,
        steps: items.reject { _1["type"] == "agent_message" }.map { step(_1) } }
    end
  rescue JSON::ParserError
    { answer: "", is_error: true, error: "unparsable output: #{out[0, 300]} #{err[0, 300]}" }
  end

  # The tool calls in one Claude Code event, short: the tool and its command, file or pattern.
  def self.claude_steps(event)
    return [] unless event["type"] == "assistant"

    Array(event.dig("message", "content")).select { _1["type"] == "tool_use" }.map do |use|
      input = use["input"] || {}
      "#{use['name']}: #{(input['command'] || input['file_path'] || input['pattern'] || input.to_json).to_s[0, 400]}"
    end
  end

  # One entry per model call, in order: the tokens it read new, wrote to the cache, read from the cache, wrote out,
  # and the bytes of tool results that came back before the next call. A message split over several events keeps
  # one usage, so calls are keyed by message id. The stream's usage holds only part of a call's output: `final`
  # (message id => message, from Claude Code's transcripts, see final_usage) gives the whole of it, the cache writes
  # by lifetime and the model.
  def self.claude_calls(events, final = {})
    calls = {}
    last = nil
    events.each do |e|
      case e["type"]
      when "assistant"
        id = e.dig("message", "id")
        u = e.dig("message", "usage") || {}
        last = calls[id] ||= { input: 0, cache_write: 0, cache_read: 0, output: 0, result_bytes: 0 }
        last.merge!(input: u["input_tokens"].to_i, cache_write: u["cache_creation_input_tokens"].to_i,
                    cache_read: u["cache_read_input_tokens"].to_i, output: [last[:output], u["output_tokens"].to_i].max)
        if (m = final[id])
          fu = m["usage"]
          last.merge!(output: fu["output_tokens"].to_i, write_5m: fu.dig("cache_creation", "ephemeral_5m_input_tokens").to_i,
                      write_1h: fu.dig("cache_creation", "ephemeral_1h_input_tokens").to_i, model: m["model"])
        end
      when "user"
        next unless last

        Array(e.dig("message", "content")).select { _1.is_a?(Hash) && _1["type"] == "tool_result" }.each do |r|
          shown = r["content"]
          shown = shown.map { _1.is_a?(Hash) ? _1["text"].to_s : _1.to_s }.join if shown.is_a?(Array)
          last[:result_bytes] += shown.to_s.bytesize
        end
      end
    end
    calls.values
  end

  # A Claude Code session's transcript and its subagents'.
  def self.session_transcripts(sid)
    path = sid && Dir.glob(File.expand_path("~/.claude/projects/*/#{sid}.jsonl")).first or return []

    [path, *Dir[File.join(path.delete_suffix(".jsonl"), "subagents", "*.jsonl")]]
  end

  # Message id => the final message (usage and model) of every assistant message in Claude Code transcripts.
  def self.final_usage(paths)
    paths.each_with_object({}) do |path, all|
      File.foreach(path) do |line|
        m = (JSON.parse(line)["message"] rescue nil)
        all[m["id"]] = m if m.is_a?(Hash) && m["id"] && m["usage"].is_a?(Hash)
      end
    end
  end

  # USD per million tokens for Opus 5.5 and Haiku 5.5 (prompts up to 100k): input, cache read, output, five-minute
  # and one-hour cache writes [platform.claude.com/docs/en/about-claude/pricing].
  PRICES = { "opus" => [4.0, 0.20, 20.0, 5.0, 8.0], "haiku" => [0.10, 0.01, 0.50, 0.125, 0.20] }.freeze

  # The USD of one call from claude_calls. Without the write lifetimes, writes count at the one-hour price.
  def self.usd(call)
    c = call.transform_keys(&:to_s)
    i, r, o, w5, w1 = PRICES[c["model"].to_s.include?("haiku") ? "haiku" : "opus"]
    w = c.key?("write_5m") ? c["write_5m"].to_i * w5 + c["write_1h"].to_i * w1 : c["cache_write"].to_i * w1
    (c["input"].to_i * i + c["cache_read"].to_i * r + c["output"].to_i * o + w) / 1e6
  end

  # One Codex step, short: what kind, and the command or tool it ran.
  def self.step(item)
    what = item["command"] || [item["server"], item["tool"]].compact.join(".")
    code = item.dig("arguments", "code")
    return "#{item['type']}: #{what} #{code.to_s[0, 400].inspect}" if code
    what = item["changes"].map { _1["path"].to_s }.join(",") if what.to_s.empty? && item["changes"].is_a?(Array)
    "#{item['type']}: #{what.to_s.gsub(/\s+/, ' ')[0, 120]}"
  end

  def self.run_one(tool, arm, model, task)
    root = File.realpath(Dir.mktmpdir("rax-g5p-"))
    project = File.join(root, "project")
    FileUtils.mkdir_p(project)
    system("git", "init", "-q", project, exception: true)
    materialize(project, task.fetch("files"))
    system("git", "-C", project, "add", "-A", exception: true)
    system("git", "-C", project, "-c", "user.name=g5p", "-c", "user.email=g5p@invalid", "commit", "-qm", "fixture",
           exception: true)
    env = { "RAX_HOME" => File.join(root, "rax-home") }
    env["CODEX_HOME"] = codex_home(arm, root) if tool == "codex"
    env["PATH"] = "#{File.join(REPO, 'bin')}#{File::PATH_SEPARATOR}#{ENV['PATH']}" if %w[rax-shell rax-code].include?(arm)
    cmd = send(tool, arm, model, task.fetch("prompt"), root)
    out, err, status = Open3.capture3(env, "timeout", TIMEOUT.to_s, *cmd, chdir: project)
    reply = parse(tool, out, err)
    # Ruby turns as RAX's journal counts them, where the server got RAX_HOME.
    journals = Dir.glob(File.join(root, "rax-home", "projects", "*", "journal.jsonl"))
    reply[:ruby_turns] = journals.sum { |j| File.readlines(j).count { _1.match?(/"t":"turn_(end|killed)"/) } }
    [reply, read_project(project), status.exitstatus]
  ensure
    system("pkill", "-f", "cli.rb host #{project}") if project # the host `rax ruby` started for this run
    FileUtils.rm_rf(root) if root
  end

  def self.main(argv)
    tool, arm, label, model, repeats, *ids = argv
    arms = tool == "codex" ? %w[plain rax rax-noskill rax-onecall rax-shell rax-code] : %w[plain rax rax-shell rax-code]
    unless %w[claude codex].include?(tool) && arms.include?(arm) && repeats
      raise ArgumentError, "usage: run.rb claude|codex plain|rax|rax-noskill|rax-onecall|rax-shell LABEL MODEL REPEATS [ids]"
    end

    tasks = ids.empty? ? G5P.tasks : G5P.tasks + G5P.structure_tasks
    tasks = tasks.select { ids.include?(_1["id"]) } unless ids.empty?
    results = File.join(__dir__, "results")
    FileUtils.mkdir_p(results)
    out = File.join(results, "#{label}.jsonl")
    spent = File.exist?(out) ? File.readlines(out).sum { JSON.parse(_1)["cost_usd"].to_f } : 0.0
    Integer(repeats).times do |rep|
      tasks.each do |task|
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        reply, files, exit_status = run_one(tool, arm, model, task)
        # A plan's usage limit is not a result: stop before recording it, and rerun the rest later.
        abort "stopped before #{task['id']} rep #{rep}: #{reply[:error]}" if reply[:error].to_s.include?("usage limit")
        checks = task["check"].call(files, reply[:answer])
        line = { task: task["id"], tool:, arm:, model:, rep:, exit: exit_status,
                 success: checks.all?(&:first) && !reply[:is_error], failed_checks: checks.reject(&:first).map(&:last),
                 **reply.except(:answer), answer: reply[:answer][0, 500],
                 seconds: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round }
        File.open(out, "a") { |f| f.puts(JSON.generate(line)) }
        puts JSON.generate(line.slice(:task, :tool, :arm, :rep, :success, :turns, :ruby_turns, :ruby_calls, :input,
                                      :cached, :output, :cost_usd))
        $stdout.flush
        spent += line[:cost_usd].to_f
        abort "stopped: #{spent.round(2)} USD spent, over the budget of #{BUDGET_USD}" if spent > BUDGET_USD
      end
    end
  end
end

G5P.main(ARGV) if $PROGRAM_NAME == __FILE__
