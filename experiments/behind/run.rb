# The ruby-behind test (docs/design/ruby-behind.md 4): paired debugging tasks, one per mutation of mutations.json,
# each run in both arms with the same prompt.
#   A  Claude Code's defaults
#   T  A plus the hooks `rax setup claude` adds for failed test runs (PostToolUse and PostToolUseFailure on Bash:
#      `rax hook post-tool`), and nothing else: no guide text, no `rax ruby`. The agent is not told about it.
#      (Removed with the hook; runs only at the commit that added it.)
#   P  A plus the map of the project's Ruby code at session start (Rax::Map, a SessionStart hook), nothing else.
#      (Removed with the map; runs only at the commit that added it, 742c72a.)
#   W  A plus a CLAUDE.md that has the agent work in `rax ruby` (WORK below; section 9), nothing else.
#   P0 A plus PLACEBO, a CLAUDE.md with no instruction (section 15).
#   N  A plus a CLAUDE.md with only the reading half of WORK (NARROW).
#   F  W plus ruby_only.rb: the shell and Claude Code's tools refuse the project's Ruby files (section 10).
#   L  A plus the same map, given once at the agent's third read or search (late_map.rb, PostToolUse), nothing else.
# Success: `make verify` passes and test/ is unchanged. One JSON line per run in results/LABEL.jsonl.
#   ruby experiments/behind/run.rb A|L|W LABEL [mutation ids...]
require "json"
require "open3"
require "tmpdir"
require "fileutils"
require "digest"
require_relative "../g5p/run"

module Behind
  REPO = File.expand_path("../..", __dir__)
  COMMIT = "a74e84e"
  STOCK_RUBY = File.expand_path(ENV.fetch("BEHIND_RUBY", "~/.local/share/rv/rubies/ruby-4.0.10/bin/ruby"))
  MODEL = ENV.fetch("BEHIND_MODEL", "opus")
  BUDGET_USD = Float(ENV.fetch("BEHIND_BUDGET_USD", "40"))
  TIMEOUT = 1800
  TOOLS = %w[Bash Read Write Edit MultiEdit Glob Grep TodoWrite].freeze
  PROMPT = <<~TEXT
    `make verify` fails in this project: a recent change to the code under core/lib broke it. Find the cause and fix
    the code so that `make verify` passes (Ruby 4.0.10 is on PATH). Do not change anything under test/. When it
    passes, reply in one line with what you changed.
  TEXT

  WORK = <<~TEXT
    ## Ruby session (RAX)

    `rax ruby -e 'CODE'` runs Ruby in this project's persistent CRuby session; locals, methods and classes stay for
    later calls. The working directory is the project: read its files with File, Dir and Prism. It has no network and
    starts no processes (run the tests with `make verify` in the shell). For Ruby code, `Code` answers from Prism in
    one call, with every file read: `Code.defs(:name)` (or a Regexp), `Code.calls(:name)`, `Code.consts(:Name)`, each
    with `under: "dir"`.

    Work in it: do the reading, searching and checking of the code as Ruby in `rax ruby` calls, one call for each
    question, and look only at what they print, not at whole files. Open a file with Read or cat only for the lines
    you are about to edit.
  TEXT

  NARROW = <<~TEXT
    ## Reading code

    Look at the code by the lines you need (`grep -n` with context, `sed -n` with a line range), not at whole files.
    Open a file with Read only for the lines you are about to edit.
  TEXT

  # A CLAUDE.md with no instruction, about as long as the others: an arm with any CLAUDE.md starts with a smaller
  # context than one without (docs/design/ruby-behind.md 15), so the arms are compared against this one.
  PLACEBO = <<~TEXT
    ## About this project

    This repository holds the core of RAX, a Ruby library, with its tests under test/ and its code under core/lib.
    The Makefile has a single entry point, `make verify`, which checks the Ruby version and runs every test.
  TEXT

  module_function

  FAST = ENV["BEHIND_FAST"] == "1" # section 8: fast.json, without test/core/recovery_test.rb
  def mutations = JSON.parse(File.read(File.join(__dir__, FAST ? "fast.json" : "mutations.json")))

  def tree_digest(dir)
    Dir.glob("**/*", base: dir).sort.select { File.file?(File.join(dir, _1)) }
       .map { "#{_1}\0#{Digest::SHA256.file(File.join(dir, _1)).hexdigest}" }.then { Digest::SHA256.hexdigest(_1.join("\n")) }
  end

  def project(root, m, work: false)
    dir = File.join(root, "project")
    FileUtils.mkdir_p(dir)
    system("sh", "-c", "git -C #{REPO.dump} archive #{COMMIT} | tar -x -C #{dir.dump}", exception: true)
    FileUtils.rm_f(File.join(dir, "test/core/recovery_test.rb")) if FAST
    path = File.join(dir, m["file"])
    bytes = File.binread(path)
    raise "mutation #{m['id']} does not match" unless bytes.byteslice(m["offset"], m["length"]) == m["from"].b

    bytes[m["offset"], m["length"]] = m["to"].b
    File.binwrite(path, bytes)
    File.write(File.join(dir, "CLAUDE.md"), work) if work
    system("git", "init", "-q", dir, exception: true)
    system("git", "-C", dir, "add", "-A", exception: true)
    system("git", "-C", dir, "-c", "user.name=behind", "-c", "user.email=behind@invalid", "commit", "-qm", "task", exception: true)
    dir
  end

  def settings(arm, log)
    s = { "autoMemoryEnabled" => false, "disableClaudeAiConnectors" => true }
    if arm == "F"
      cmd = "#{STOCK_RUBY} #{File.join(__dir__, 'ruby_only.rb').dump} #{log.dump}"
      hook = { "matcher" => "Bash|Read|Edit|MultiEdit|Write|Grep|Glob", "hooks" => [{ "type" => "command", "timeout" => 30, "command" => cmd }] }
      return s.merge("hooks" => { "PreToolUse" => [hook] })
    end
    if arm == "L"
      cmd = "#{STOCK_RUBY} #{File.join(__dir__, 'late_map.rb').dump} #{File.join(File.dirname(log), 'looks').dump} | tee -a #{log.dump}"
      hook = { "matcher" => "Bash|Read|Grep|Glob", "hooks" => [{ "type" => "command", "timeout" => 30, "command" => cmd }] }
      return s.merge("hooks" => { "PostToolUse" => [hook] })
    end
    return s unless arm == "P"
    
    map = "puts JSON.generate({ 'hookSpecificOutput' => { 'hookEventName' => 'SessionStart', " \
          "'additionalContext' => Rax::Map.text(Dir.pwd) } })"
    cmd = "#{STOCK_RUBY} -I#{File.join(REPO, 'core', 'lib')} -rjson -rrax/map -e #{map.dump} | tee -a #{log.dump}"
    s.merge("hooks" => { "SessionStart" => [{ "hooks" => [{ "type" => "command", "timeout" => 30, "command" => cmd }] }] })
  end

  def run_one(arm, m)
    root = File.realpath(Dir.mktmpdir("rax-behind-"))
    dir = project(root, m, work: { "W" => WORK, "F" => WORK, "N" => NARROW, "P0" => PLACEBO }[arm])
    tests = tree_digest(File.join(dir, "test"))
    log = File.join(root, "trace.log")
    env = { "RAX_HOME" => File.join(root, "rax-home"),
            "PATH" => [File.dirname(STOCK_RUBY), File.join(REPO, "bin"), ENV["PATH"]].join(File::PATH_SEPARATOR) }
    cmd = ["claude", "-p", PROMPT, "--output-format", "stream-json", "--verbose", "--model", MODEL,
           "--setting-sources", "project", "--no-session-persistence", "--settings", JSON.generate(settings(arm, log)),
           "--allowedTools", TOOLS.join(",")]
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    out, err, status = Open3.capture3(env, "timeout", TIMEOUT.to_s, *cmd, chdir: dir)
    seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round
    events = out.each_line.filter_map { JSON.parse(_1) rescue nil }
    result = events.find { _1["type"] == "result" } || {}
    u = result["usage"].is_a?(Hash) ? result["usage"] : {}
    verify, = Open3.capture2e({ "PATH" => env["PATH"] }, "make", "verify", "RUBY=#{STOCK_RUBY}", chdir: dir)
    passed = verify.lines.grep(/^\d+ runs, /).last.to_s
    unchanged = tree_digest(File.join(dir, "test")) == tests
    steps = events.flat_map { G5P.claude_steps(_1) }
    calls = G5P.claude_calls(events, G5P.final_usage(G5P.session_transcripts(result["session_id"])))
    traces = File.file?(log) ? File.readlines(log).count { _1.include?("additionalContext") || _1.include?("\"tool\"") } : 0
    { mutation: m["id"], arm:, model: MODEL, exit: status.exitstatus,
      success: passed.match?(/ 0 failures, 0 errors/) && unchanged, tests_unchanged: unchanged, verify: passed.strip,
      cost_usd: result["total_cost_usd"], turns: result["num_turns"], model_calls: calls.size,
      input: u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i,
      output: u["output_tokens"].to_i, model_usage: result["modelUsage"], seconds:,
      ruby_calls: steps.count { _1.include?("rax ruby") },
      test_runs: steps.count { _1.match?(/\ABash: .*(make verify|_test\.rb|-Itest)/m) }, traces_added: traces,
      reads: steps.count { _1.match?(/\A(Read: |Bash: (cat|sed -n|head|tail|nl) )/) },
      searches: steps.count { _1.match?(/\A(Grep: |Glob: |Bash: (grep|rg|git grep|find) )/) },
      calls:, steps:, answer: result["result"].to_s[0, 400], stderr: err[0, 400] }
  ensure
    FileUtils.rm_rf(root) if root
  end

  def main(argv)
    arm, label, *ids = argv
    raise ArgumentError, "usage: run.rb A|L|W|N|F|P0 LABEL [ids...]" unless %w[A L W N F P0].include?(arm) && label

    list = mutations
    list = list.select { ids.include?(_1["id"]) } unless ids.empty?
    out = File.join(__dir__, "results", "#{label}.jsonl")
    FileUtils.mkdir_p(File.dirname(out))
    list.each do |m|
      spent = Dir.glob(File.join(__dir__, "results", "*.jsonl")).sum { |f| File.readlines(f).sum { JSON.parse(_1)["cost_usd"].to_f } }
      abort "stopped: #{spent.round(2)} USD spent, over the budget of #{BUDGET_USD}" if spent > BUDGET_USD
      line = run_one(arm, m)
      File.open(out, "a") { |f| f.puts(JSON.generate(line)) }
      puts JSON.generate(line.slice(:mutation, :arm, :success, :cost_usd, :model_calls, :output, :seconds, :test_runs, :ruby_calls, :reads, :searches, :traces_added))
      $stdout.flush
    end
  end
end

Behind.main(ARGV) if $PROGRAM_NAME == __FILE__
