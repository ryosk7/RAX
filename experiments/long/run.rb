# frozen_string_literal: true

# Long work in Claude Code, judged by tests: the quality test of rax-memory.md 8 (withdrawn) and the test of
# fewer-calls.md 4.
#   A  Claude Code's defaults
#   B  autoCompactWindow 100,000 (Claude Code's own compaction only)
#   M  R, with the context replaced instead of growing: every session ends after TURNS turns and a new one goes on,
#      starting from the index of the record of the work (rax-memory.md 10); never compacted
#   R  what `rax setup claude` writes, with its guide as the system prompt (docs/design/fewer-calls.md); arm C, RAX
#      memory, ran at commit 7c9220e and was removed with that design
# A task is a past commit of this repository: the project is its parent with the commit's tests, the prompt asks to
# make them pass, and success is `make verify` passing with test/ unchanged. Usage, from the repository root:
#   ruby experiments/long/run.rb A|B|R|M LABEL [task ids...]
# Results: one JSON line per run in experiments/long/results/LABEL.jsonl.

require "json"
require "open3"
require "tmpdir"
require "fileutils"
require "digest"
require_relative "../g5p/run"

module Long
  REPO = File.expand_path("../..", __dir__)
  STOCK_RUBY = File.expand_path(ENV.fetch("LONG_RUBY", "~/.local/share/rv/rubies/ruby-4.0.10/bin/ruby"))
  TIMEOUT = 3600
  BUDGET_USD = Float(ENV.fetch("LONG_BUDGET_USD", "60"))
  MODEL = ENV.fetch("LONG_MODEL", "opus")
  WINDOW = 100_000
  TURNS = 8
  SESSIONS = 10
  CONTINUE = "Continue the work in this project. RAX gave you the index of its record above: the task is its " \
             "first prompt. Do not start over; finish the task."
  TOOLS = %w[Bash Read Write Edit MultiEdit Glob Grep TodoWrite Task].freeze

  # Chosen before any run (rax-memory.md 8): commits that add code and tests, whose tests fail on the parent and
  # pass at the commit with `make verify` on Ruby 4.0.10.
  TASKS = {
    "journal" => "a74e84e",
    "functions" => "bca8cdd",
    "methods" => "191a2cb",
  }.freeze

  module_function

  def sh(*cmd, **opts) = system(*cmd, exception: true, **opts)

  def tree_digest(dir)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).sort.select { File.file?(File.join(dir, _1)) }
       .map { "#{_1}\0#{Digest::SHA256.file(File.join(dir, _1)).hexdigest}" }.then { Digest::SHA256.hexdigest(_1.join("\n")) }
  end

  def project(root, commit)
    dir = File.join(root, "project")
    FileUtils.mkdir_p(dir)
    sh("sh", "-c", "git -C #{REPO.dump} archive #{commit}^ | tar -x -C #{dir.dump}")
    FileUtils.rm_rf(File.join(dir, "test"))
    sh("sh", "-c", "git -C #{REPO.dump} archive #{commit} test | tar -x -C #{dir.dump}")
    sh("git", "init", "-q", dir)
    sh("git", "-C", dir, "add", "-A")
    sh("git", "-C", dir, "-c", "user.name=long", "-c", "user.email=long@invalid", "commit", "-qm", "task")
    dir
  end

  def prompt(commit)
    subject = `git -C #{REPO.dump} log -1 --format=%s #{commit}`.strip
    changed = `git -C #{REPO.dump} diff --name-only #{commit}^ #{commit} -- test`.split
    <<~TEXT
      Implement this change in the project: "#{subject}".
      The tests that describe it are already in place: #{changed.join(', ')}. The design documents under docs/ give
      the intent. Make every test pass with `make verify` (Ruby 4.0.10 is on PATH), without changing any file under
      test/. Reply with a short account of what you changed when the tests pass.
    TEXT
  end

  def settings(arm)
    s = { "autoMemoryEnabled" => false, "disableClaudeAiConnectors" => true }
    s["autoCompactWindow"] = WINDOW if arm == "B"
    Rax::Setup.claude_settings!(s) if %w[R M].include?(arm)
    s
  end

  # The cost of the model calls before the first edit is the part `rax ruby` can fold (fewer-calls.md 1).
  def calls_before_edit(events)
    ids = []
    events.each do |e|
      next unless e["type"] == "assistant"

      uses = Array(e.dig("message", "content")).select { _1["type"] == "tool_use" }
      break if uses.any? { %w[Write Edit MultiEdit NotebookEdit].include?(_1["name"]) }

      ids |= [e.dig("message", "id")]
    end
    ids.size
  end

  def run_one(arm, id)
    commit = TASKS.fetch(id)
    root = File.realpath(Dir.mktmpdir("rax-long-"))
    dir = project(root, commit)
    tests = tree_digest(File.join(dir, "test"))
    env = { "RAX_HOME" => File.join(root, "rax-home"),
            "PATH" => [File.dirname(STOCK_RUBY), File.join(REPO, "bin"), ENV["PATH"]].join(File::PATH_SEPARATOR) }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    sessions = []
    loop do
      text = sessions.empty? ? prompt(commit) : CONTINUE
      cmd = ["claude", "-p", text, "--output-format", "stream-json", "--verbose", "--model", MODEL,
             "--setting-sources", "project", "--no-session-persistence", "--settings", JSON.generate(settings(arm)),
             "--allowedTools", TOOLS.join(",")]
      cmd += ["--append-system-prompt", Rax::Setup::GUIDE] if %w[R M].include?(arm)
      cmd += ["--max-turns", TURNS.to_s] if arm == "M"
      left = TIMEOUT - (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
      break if left < 60

      out, err, status = Open3.capture3(env, "timeout", left.round.to_s, *cmd, chdir: dir)
      evs = out.each_line.filter_map { JSON.parse(_1) rescue nil }
      sessions << { events: evs, err:, status:, result: evs.find { _1["type"] == "result" } || {} }
      break unless arm == "M" && sessions.last[:result]["subtype"] == "error_max_turns" && sessions.size < SESSIONS
    end
    events = sessions.flat_map { _1[:events] }
    err = sessions.map { _1[:err] }.join
    status = sessions.last[:status]
    result = sessions.last[:result].merge(
      "total_cost_usd" => sessions.sum { _1[:result]["total_cost_usd"].to_f },
      "num_turns" => sessions.sum { _1[:result]["num_turns"].to_i },
      "usage" => %w[input_tokens cache_creation_input_tokens cache_read_input_tokens output_tokens].to_h { |k| [k, sessions.sum { _1[:result].dig("usage", k).to_i }] },
      "modelUsage" => sessions.map { _1[:result]["modelUsage"] || {} }.reduce({}) { |a, m| a.merge(m) { |_, x, y| x.merge(y) { |_, p, q| p.is_a?(Numeric) ? p + q : q } } })
    u = result["usage"]
    verify, = Open3.capture2e({ "PATH" => env["PATH"] }, "make", "verify", "RUBY=#{STOCK_RUBY}", chdir: dir)
    passed = verify.lines.grep(/^\d+ runs, /).last.to_s
    unchanged = tree_digest(File.join(dir, "test")) == tests
    calls = G5P.claude_calls(events, G5P.final_usage(sessions.flat_map { G5P.session_transcripts(_1[:result]["session_id"]) }))
    { task: id, commit:, arm:, model: MODEL, exit: status.exitstatus,
      success: passed.match?(/ 0 failures, 0 errors/) && unchanged, tests_unchanged: unchanged, verify: passed.strip,
      is_error: result["is_error"], turns: result["num_turns"], cost_usd: result["total_cost_usd"],
      input: u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i,
      cached: u["cache_read_input_tokens"].to_i, output: u["output_tokens"].to_i, model_calls: calls.size,
      max_call: calls.map { _1[:input] + _1[:cache_write] + _1[:cache_read] }.max,
      compactions: events.count { _1["type"] == "system" && _1["subtype"].to_s.include?("compact") },
      sessions: sessions.size, model_usage: result["modelUsage"], calls_before_edit: calls_before_edit(events),
      rax_ruby_calls: events.flat_map { G5P.claude_steps(_1) }.count { _1.match?(/\ABash: .*\brax ruby\b/m) },
      seconds: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round, calls:,
      steps: events.flat_map { G5P.claude_steps(_1) }, answer: result["result"].to_s[0, 800], stderr: err[0, 500] }
  ensure
    system("pkill", "-f", "cli.rb host #{dir}") if dir
    FileUtils.rm_rf(root) if root
  end

  def main(argv)
    arm, label, *ids = argv
    raise ArgumentError, "usage: run.rb A|B|R LABEL [#{TASKS.keys.join("|")}...]" unless %w[A B R M].include?(arm) && label

    ids = TASKS.keys if ids.empty?
    out = File.join(__dir__, "results", "#{label}.jsonl")
    FileUtils.mkdir_p(File.dirname(out))
    spent = Dir.glob(File.join(__dir__, "results", "*.jsonl")).sum { |f| File.readlines(f).sum { JSON.parse(_1)["cost_usd"].to_f } }
    ids.each do |id|
      abort "stopped: #{spent.round(2)} USD spent, over the budget of #{BUDGET_USD}" if spent > BUDGET_USD
      line = run_one(arm, id)
      File.open(out, "a") { |f| f.puts(JSON.generate(line)) }
      puts JSON.generate(line.slice(:task, :arm, :success, :verify, :turns, :model_calls, :max_call, :compactions, :sessions,
                                    :calls_before_edit, :rax_ruby_calls, :input, :cost_usd, :seconds))
      $stdout.flush
      spent += line[:cost_usd].to_f
    end
  end
end

Long.main(ARGV) if $PROGRAM_NAME == __FILE__
