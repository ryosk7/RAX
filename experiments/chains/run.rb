# The chains test (docs/design/ruby-behind.md 14): the tasks of tasks.rb, each in two arms with the same prompt.
#   A  Claude Code's defaults (rax on PATH, untold)
#   P  A plus PLACEBO, a CLAUDE.md with no instruction (section 15)
#   I  A plus the CLAUDE.md of a real project: `@AGENTS.md`, the project's own instructions (section 16)
#   J  I plus GATHER
#   K  I plus BATCH: run the steps that need no judging of their output as one script (section 17)
#   R  A plus a CLAUDE.md that has the agent gather the facts in one `rax ruby` call and print only the answers
# Success: every answer right and no file changed. One JSON line per run in results/LABEL.jsonl. All tasks of an
# arm, or both arms, can run at once (start one process per task and arm).
#   ruby experiments/chains/run.rb A|R LABEL [task ids...]
#   ruby experiments/chains/run.rb tasks        (prints the tasks)
# CHAINS_SET=edit takes the edit tasks (section 16) instead of the questions.
require "json"
require "open3"
require "tmpdir"
require "fileutils"
require "digest"
require_relative "tasks"
require_relative "../g5p/run"

module ChainsRun
  REPO = File.expand_path("../..", __dir__)
  COMMIT = "a74e84e"
  STOCK_RUBY = File.expand_path(ENV.fetch("CHAINS_RUBY", "~/.local/share/rv/rubies/ruby-4.0.10/bin/ruby"))
  MODEL = ENV.fetch("CHAINS_MODEL", "opus")
  TIMEOUT = 900
  TOOLS = %w[Bash Read Write Edit MultiEdit Glob Grep TodoWrite].freeze
  GATHER = <<~TEXT
    ## Ruby session (RAX)

    `rax ruby -e 'CODE'` runs Ruby in this project's persistent CRuby session; locals, methods and classes stay for
    later calls. The working directory is the project: read its files with File, Dir and Prism. It has no network and
    starts no processes (run commands in the shell). For Ruby code, `Code` answers from Prism in one call, with every
    file read: `Code.defs(:name)` (or a Regexp), `Code.calls(:name)`, `Code.consts(:Name)`, each with `under: "dir"`.

    When a task needs several facts from the code, gather them all in one `rax ruby` call, as one program, and print
    only the answers, not the files or lists you looked through.
  TEXT

  # A CLAUDE.md with no instruction, about as long as the others: an arm with any CLAUDE.md starts with a smaller
  # context than one without (docs/design/ruby-behind.md 15), so the arms are compared against this one.
  PLACEBO = <<~TEXT
    ## About this project

    This repository holds the core of RAX, a Ruby library, with its tests under test/ and its code under core/lib.
    The Makefile has a single entry point, `make verify`, which checks the Ruby version and runs every test.
  TEXT

  BATCH = <<~TEXT
    ## Running steps

    When the next steps do not depend on judging the output of the ones before, run them together as one shell
    command or script, and print only what you need from them.
  TEXT

  module_function

  def project(root, work: nil)
    dir = File.join(root, "project")
    FileUtils.mkdir_p(dir)
    system("sh", "-c", "git -C #{REPO.dump} archive #{COMMIT} | tar -x -C #{dir.dump}", exception: true)
    FileUtils.rm_f(File.join(dir, "test/core/recovery_test.rb"))
    File.write(File.join(dir, "CLAUDE.md"), work) if work
    system("git", "init", "-q", dir, exception: true)
    system("git", "-C", dir, "add", "-A", exception: true)
    system("git", "-C", dir, "-c", "user.name=chains", "-c", "user.email=chains@invalid", "commit", "-qm", "task", exception: true)
    dir
  end

  def tasks
    @tasks ||= Dir.mktmpdir("rax-chains-") do |root|
      case ENV["CHAINS_SET"]
      when "edit" then Chains.edit_tasks(project(root), STOCK_RUBY)
      when "discovery" then Chains.discovery_tasks(project(root))
      else Chains.tasks(project(root), STOCK_RUBY)
      end
    end
  end

  def digest(dir) = Digest::SHA256.hexdigest(`git -C #{dir.dump} status --porcelain`)

  def run_one(arm, task)
    root = File.realpath(Dir.mktmpdir("rax-chains-"))
    dir = project(root, work: { "R" => GATHER, "P" => PLACEBO, "I" => "@AGENTS.md\n", "J" => "@AGENTS.md\n\n#{GATHER}", "K" => "@AGENTS.md\n\n#{BATCH}" }[arm])
    clean = digest(dir)
    env = { "RAX_HOME" => File.join(root, "rax-home"),
            "PATH" => [File.dirname(STOCK_RUBY), File.join(REPO, "bin"), ENV["PATH"]].join(File::PATH_SEPARATOR) }
    settings = { "autoMemoryEnabled" => false, "disableClaudeAiConnectors" => true }
    cmd = ["claude", "-p", task["prompt"], "--output-format", "stream-json", "--verbose", "--model", MODEL,
           "--setting-sources", "project", "--no-session-persistence", "--settings", JSON.generate(settings),
           "--allowedTools", TOOLS.join(",")]
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    out, err, status = Open3.capture3(env, "timeout", TIMEOUT.to_s, *cmd, chdir: dir)
    seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round
    events = out.each_line.filter_map { JSON.parse(_1) rescue nil }
    result = events.find { _1["type"] == "result" } || {}
    if task["edit"]
      ok, why = Chains.check_edit(task, dir, project(File.join(root, "pristine")), STOCK_RUBY)
      unchanged = true
    else
      ok, why = Chains.check(task, result["result"])
      unchanged = digest(dir) == clean
    end
    steps = events.flat_map { G5P.claude_steps(_1) }
    calls = G5P.claude_calls(events, G5P.final_usage(G5P.session_transcripts(result["session_id"]))).map { _1.transform_keys(&:to_s) }
    { task: task["id"], facts: task["facts"], arm:, model: MODEL, exit: status.exitstatus, success: ok && unchanged,
      why: unchanged ? why : "changed files", cost_usd: result["total_cost_usd"], model_calls: calls.size,
      output: result.dig("usage", "output_tokens").to_i, seconds:, ruby_calls: steps.count { _1.include?("rax ruby") },
      result_bytes: calls.sum { _1["result_bytes"].to_i }, calls:, steps:, answer: result["result"].to_s[0, 600],
      stderr: err[0, 300] }
  ensure
    FileUtils.rm_rf(root) if root
  end

  def main(argv)
    arm, label, *ids = argv
    if arm == "tasks"
      tasks.each { puts JSON.generate(_1) }
      return
    end
    raise ArgumentError, "usage: run.rb A|R|P|I|J|K LABEL [ids...]" unless %w[A R P I J K].include?(arm) && label

    list = tasks
    list = list.select { ids.include?(_1["id"]) } unless ids.empty?
    out = File.join(__dir__, "results", "#{label}.jsonl")
    FileUtils.mkdir_p(File.dirname(out))
    list.each do |t|
      line = run_one(arm, t)
      File.open(out, "a") { |f| f.flock(File::LOCK_EX); f.puts(JSON.generate(line)) }
      puts JSON.generate(line.slice(:task, :arm, :success, :why, :cost_usd, :model_calls, :ruby_calls, :seconds))
    end
  end
end

ChainsRun.main(ARGV) if $PROGRAM_NAME == __FILE__
