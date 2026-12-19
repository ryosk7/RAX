# frozen_string_literal: true

# Runs the C9 tasks through Claude Code headless (claude -p), with or without the RAX plugin, and appends one JSON
# line per run to results/<label>.jsonl (PROTOCOL.md). Usage, from the repository root:
#   ruby experiments/c9/run.rb plain|rax LABEL MODEL REPEATS [task ids...]
# CLAUDE_BIN names the claude binary (default: claude on PATH).

require "json"
require "open3"
require "tmpdir"
require "fileutils"
require_relative "../s9/checks"
require_relative "tasks"

module C9
  REPO = File.expand_path("../..", __dir__)
  BASE_TOOLS = %w[Read Write Edit Glob Grep Bash].freeze
  RAX_TOOL = "mcp__plugin_rax_rax__ruby"
  TIMEOUT = 1800
  # --strict-mcp-config would also drop the plugin's server, so the person's own servers are hidden instead.
  DISALLOWED_MCP = ENV.fetch("C9_DISALLOWED_MCP", "")
  BUDGET_USD = Float(ENV.fetch("C9_BUDGET_USD", "40"))

  # The project as the checks see it: every file under the project, by relative path.
  FinalWorld = Struct.new(:files, :notes, :mail)

  def self.materialize(project, files)
    files.each do |rel, text|
      path = File.join(project, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, text)
    end
  end

  def self.read_project(project)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: project).reject { _1.start_with?(".git/") || _1 == ".git" }
       .select { File.file?(File.join(project, _1)) && !File.symlink?(File.join(project, _1)) }
       .to_h { [_1, File.binread(File.join(project, _1)).force_encoding("UTF-8")] }
  end

  def self.command(arm, model, prompt)
    tools = BASE_TOOLS + (arm == "rax" ? [RAX_TOOL] : [])
    cmd = [ENV.fetch("CLAUDE_BIN", "claude"), "-p", prompt, "--output-format", "json", "--model", model,
           "--setting-sources", "project", "--no-session-persistence",
           "--settings", JSON.generate("autoMemoryEnabled" => false, "disableClaudeAiConnectors" => true),
           "--disallowedTools", DISALLOWED_MCP, "--allowedTools", tools.join(",")]
    cmd += ["--plugin-dir", REPO] if arm == "rax"
    cmd.reject!(&:empty?)
    cmd
  end

  def self.run_one(arm, model, task)
    root = File.realpath(Dir.mktmpdir("rax-c9-"))
    project = File.join(root, "project")
    FileUtils.mkdir_p(project)
    system("git", "init", "-q", project, exception: true)
    materialize(project, task.fetch("files", {}))
    env = { "RAX_HOME" => File.join(root, "rax-home") }
    out, err, status = Open3.capture3(env, *command(arm, model, task.fetch("prompt")), chdir: project)
    reply = begin
      JSON.parse(out)
    rescue JSON::ParserError
      { "is_error" => true, "result" => "unparsable output: #{out[0, 300]} #{err[0, 300]}" }
    end
    world = FinalWorld.new(read_project(project), [], [])
    # How many ruby tool turns the run made, from the session journals RAX wrote.
    turns = Dir.glob(File.join(root, "rax-home", "projects", "*", "journal.jsonl")).sum do |j|
      File.readlines(j).count { _1.include?('"t":"turn_end"') || _1.include?('"t":"turn_killed"') }
    end
    [reply, world, status.exitstatus, turns]
  ensure
    FileUtils.rm_rf(root) if root
  end

  def self.main(argv)
    arm, label, model, repeats, *ids = argv
    raise ArgumentError, "usage: run.rb plain|rax LABEL MODEL REPEATS [ids]" unless %w[plain rax].include?(arm) && repeats

    tasks = C9.tasks
    tasks = tasks.select { ids.include?(_1["id"]) } unless ids.empty?
    results = File.join(__dir__, "results")
    FileUtils.mkdir_p(results)
    out = File.join(results, "#{label}.jsonl")
    # The budget counts every run already in this label's results, so repeated invocations share it.
    spent = File.exist?(out) ? File.readlines(out).sum { JSON.parse(_1)["cost_usd"].to_f } : 0.0
    Integer(repeats).times do |rep|
      tasks.each do |task|
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        reply, world, exit_status, ruby_turns = run_one(arm, model, task)
        answer = reply["result"].to_s
        checks = S9::Checks.run(task, world, answer)
        usage = reply["usage"].is_a?(Hash) ? reply["usage"] : {}
        line = {
          task: task["id"], arm: arm, model: model, rep: rep, success: checks.all?(&:first) && reply["is_error"] != true,
          failed_checks: checks.reject(&:first).map(&:last), exit: exit_status, is_error: reply["is_error"],
          num_turns: reply["num_turns"], ruby_turns: ruby_turns, cost_usd: reply["total_cost_usd"],
          input: usage["input_tokens"].to_i, cache_creation: usage["cache_creation_input_tokens"].to_i,
          cache_read: usage["cache_read_input_tokens"].to_i, output: usage["output_tokens"].to_i,
          model_usage: reply["modelUsage"], answer: answer[0, 500],
          seconds: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round
        }
        File.open(File.join(results, "#{label}.jsonl"), "a") { |f| f.puts(JSON.generate(line)) }
        puts JSON.generate(line.slice(:task, :arm, :rep, :success, :num_turns, :ruby_turns, :input, :cache_read, :output, :cost_usd))
        $stdout.flush
        spent += line[:cost_usd].to_f
        abort "stopped: #{spent.round(2)} USD spent, over the budget of #{BUDGET_USD}" if spent > BUDGET_USD
      end
    end
  end
end

C9.main(ARGV) if $PROGRAM_NAME == __FILE__
