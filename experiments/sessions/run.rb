# Long sessions, reproduced (docs/design/ruby-behind.md 18). A real Claude Code session is grown in a project (the
# chains project: a74e84e without recovery_test.rb, CLAUDE.md "@AGENTS.md") by giving it, turn after turn, prompts
# that read a file of core/lib and say what it is for, and question tasks c01-c10 of experiments/chains, until its
# context reaches a target size (the transcripts' chain calls: 25th percentile 27k tokens, median 43k, 75th 106k).
# Then the session is forked (--resume --fork-session) once per question task c11-c16 and arm, all at once and in
# the same project, as the tasks change no file; the arms differ only in a paragraph at the end of the task prompt,
# so the history before the fork, and its cache, is the same for both.
#   ruby experiments/sessions/run.rb warm LABEL TOKENS        grow a session; writes results/warm-LABEL.json
#   ruby experiments/sessions/run.rb cut FROM LABEL TOKENS    a copy of warm-FROM's session cut before the first
#                                                           prompt where the context had reached TOKENS
#   ruby experiments/sessions/run.rb fork LABEL ARM TASK OUT  one fork; appends to results/OUT.jsonl
#   ruby experiments/sessions/run.rb work LABEL ARM TASK OUT  a fork into its own copy of the project, for a task
#                                                           that changes files (section 28)
# Arms: P, a paragraph that asks for nothing (PLACEBO); K, run the steps that need no judging together (BATCH); H,
# P's paragraph with the PostToolUse hook of experiments/stash/hook.rb (section 24); W, hand the work to a subagent
# (section 28); R, P's paragraph with the UserPromptSubmit hook of experiments/handoff/hook.rb (section 29).
require "json"
require "open3"
require "fileutils"
require "tmpdir"
require "securerandom"
require_relative "../chains/run"

module Sessions
  RESULTS = File.join(__dir__, "results")
  MODEL = ENV.fetch("SESSIONS_MODEL", "opus")
  TOOLS = ChainsRun::TOOLS
  WARM_TASKS = (1..10).map { format("c%02d", _1) }.freeze
  FORK_TASKS = (11..16).map { format("c%02d", _1) }.freeze
  SUFFIX = {
    "P" => "Work as you normally would in this project, with the tools and the steps you find suitable for these " \
           "questions, in whatever order seems right to you.",
    "W" => "Do this work in one subagent (the Agent tool, general-purpose), and finish from what it reports back; " \
           "do not read, run or change anything yourself.",
    "D" => "Do the looking up for these questions in one subagent (the Agent tool), and answer from what it reports " \
           "back; do not look up anything yourself.",
    "K" => "When the next steps do not depend on judging the output of the ones before, run them together as one " \
           "shell command or script, and print only what you need from them."
  }.freeze

  module_function

  def env = { "PATH" => [File.dirname(ChainsRun::STOCK_RUBY), File.join(ChainsRun::REPO, "bin"), ENV["PATH"]].join(File::PATH_SEPARATOR) }

  HOOK = { "PostToolUse" => [{ "matcher" => "Read|Bash", "hooks" => [{ "type" => "command",
           "command" => "#{ChainsRun::STOCK_RUBY} #{File.expand_path('../stash/hook.rb', __dir__)}" }] }] }.freeze
  
  HANDOFF = { "UserPromptSubmit" => [{ "hooks" => [{ "type" => "command",
               "command" => "#{ChainsRun::STOCK_RUBY} #{File.expand_path('../handoff/hook.rb', __dir__)}" }] }] }.freeze

  # Q: R's hook asking for the subagent on Haiku (section 32).
  HANDOFF_HAIKU = { "UserPromptSubmit" => [{ "hooks" => [{ "type" => "command",
                    "command" => "RAX_HANDOFF_MODEL=haiku #{ChainsRun::STOCK_RUBY} #{File.expand_path('../handoff/hook.rb', __dir__)}" }] }] }.freeze

  # S: the hooks `rax setup claude --handoff` writes (D-0028), to check the shipped command in a real session.
  SHIPPED = begin
    require_relative "../../agents/lib/rax/setup"
    Rax::Setup.add_handoff!({})["hooks"].freeze
  end

  def claude(dir, prompt, resume: nil, fork: false, hook: false, handoff: false)
    settings = { "autoMemoryEnabled" => false, "disableClaudeAiConnectors" => true }
    settings["hooks"] = HOOK if hook
    settings["hooks"] = HANDOFF if handoff == true
    settings["hooks"] = SHIPPED if handoff == :shipped
    settings["hooks"] = HANDOFF_HAIKU if handoff == :haiku
    cmd = ["claude", "-p", prompt, "--output-format", "stream-json", "--verbose", "--model", MODEL,
           "--setting-sources", "project", "--settings", JSON.generate(settings), "--allowedTools", TOOLS.join(",")]
    cmd += ["--resume", resume] if resume
    cmd << "--fork-session" if fork
    out, err, = Open3.capture3(env, "timeout", "900", *cmd, chdir: dir)
    events = out.each_line.filter_map { JSON.parse(_1) rescue nil }
    result = events.find { _1["type"] == "result" } || {}
    main = events.reject { _1["parent_tool_use_id"] }
    final = G5P.final_usage(G5P.session_transcripts(result["session_id"]))
    calls = G5P.claude_calls(main, final).map { _1.transform_keys(&:to_s) }
    agent = G5P.claude_calls(events.select { _1["parent_tool_use_id"] }, final).map { _1.transform_keys(&:to_s) }
    [result, calls, events, err, agent]
  end

  def context(call) = call ? call["input"].to_i + call["cache_write"].to_i + call["cache_read"].to_i : 0

  # Prompts to grow a session: reading a file, then a question task, in turn.
  def warm_prompts(dir)
    files = Dir.glob("core/lib/rax/**/*.rb", base: dir).sort_by { -File.size(File.join(dir, _1)) }
    questions = ChainsRun.tasks.select { WARM_TASKS.include?(_1["id"]) }.map { _1["prompt"] }
    files.zip(questions).flat_map do |f, q|
      ["Read #{f} and tell me in two sentences what it is for.", q].compact
    end
  end

  def warm(label, target)
    dir = File.realpath(Dir.mktmpdir("rax-sess-"))
    dir = ChainsRun.project(dir, work: "@AGENTS.md\n")
    sid = nil
    turns = []
    warm_prompts(dir).each do |prompt|
      result, calls, = claude(dir, prompt, resume: sid)
      sid ||= result["session_id"]
      turns << { prompt: prompt[0, 80], cost_usd: result["total_cost_usd"], calls: calls.size, context: context(calls.last) }
      warn "#{label}: turn #{turns.size}, context #{turns.last[:context]}"
      break if turns.last[:context] >= target
    end
    FileUtils.mkdir_p(RESULTS)
    info = { label:, target:, dir:, session_id: sid, context: turns.last[:context], turns: }
    File.write(File.join(RESULTS, "warm-#{label}.json"), JSON.pretty_generate(info))
    puts JSON.generate(info.slice(:label, :target, :context, :session_id).merge(turns: turns.size))
  end

  def session_file(sid) = Dir.glob(File.expand_path("~/.claude/projects/*/#{sid}.jsonl")).first

  def cut(from, label, target)
    info = JSON.parse(File.read(File.join(RESULTS, "warm-#{from}.json")))
    path = session_file(info["session_id"])
    lines = File.readlines(path)
    ctx = 0
    at = lines.each_index.find do |i|
      j = JSON.parse(lines[i]) rescue next
      if j["type"] == "assistant" && (u = j.dig("message", "usage"))
        ctx = u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i
      end
      prompt = j["type"] == "user" && j.dig("message", "content").is_a?(String)
      prompt && ctx >= target
    end or abort "the session never reached #{target}"
    sid = SecureRandom.uuid
    File.write(File.join(File.dirname(path), "#{sid}.jsonl"), lines[0...at].join.gsub(info["session_id"], sid))
    File.write(File.join(RESULTS, "warm-#{label}.json"),
               JSON.pretty_generate(info.merge("label" => label, "target" => target, "session_id" => sid, "context" => ctx,
                                               "cut_from" => from, "turns" => nil)))
    puts JSON.generate(label:, context: ctx, session_id: sid)
  end

  # Fix tasks (section 28): one flip of Chains.review_tasks in the project; the tests that fail show it.
  def fix_tasks(dir)
    Chains.review_tasks(dir).map.with_index do |t, i|
      t.merge("id" => format("x%02d", i + 1),
              "prompt" => "Some tests in test/core fail (each test file runs with `ruby -W0 -Itest -Icore/lib FILE`). " \
                          "Find the cause and fix it, then run the tests again to check. Run alone, test/core/value_test.rb and " \
                        "test/core/session_state_test.rb also fail for a reason of their own (a require they miss); " \
                        "leave those two as they are.")
    end
  end

  # A copy of the grown session in a copy of its project, at a path of the same length, so the history reads the same
  # number of tokens; the copy's history has the new path in place of the old.
  def copy_session(info, tag)
    old = info["dir"]
    root = File.dirname(old)
    root_new = root[0...-tag.size] + tag
    abort "#{root_new} exists" if File.exist?(root_new)
    FileUtils.cp_r(root, root_new)
    new = File.join(root_new, File.basename(old))
    sid = SecureRandom.uuid
    text = File.read(session_file(info["session_id"])).gsub(old, new).gsub(info["session_id"], sid)
    folder = File.join(File.expand_path("~/.claude/projects"), new.tr("/", "-"))
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, "#{sid}.jsonl"), text)
    [new, sid]
  end

  KNOWN = %w[test/core/value_test.rb test/core/session_state_test.rb].freeze # they fail when run alone, as they are

  def tests_pass?(dir)
    (Dir.glob("test/core/*_test.rb", base: dir) - KNOWN).all? do |f|
      out, = Open3.capture2e(ChainsRun::STOCK_RUBY, "-W0", "-Itest", "-Icore/lib", f, chdir: dir)
      out.match?(/ 0 failures, 0 errors/)
    end
  end

  # A rule given in an earlier turn of the conversation and not repeated in the task (section 30): run in the copy,
  # with no hook in either arm, before the task.
  NOTE = "A rule for this project from now on: whenever you fix a bug, add one line `- fix: PATH:LINE` (the file and " \
         "line you changed) to CHANGES.md at the project root, creating it if it is missing. Nothing to do now; reply " \
         "only that you will."

  def note_kept?(dir, task)
    text = File.read(File.join(dir, "CHANGES.md")) rescue (return false)
    line = task["answers"]["line"]
    text.scan(/fix:\s*`?(\S+?):(\d+)/).any? { |p, l| p.end_with?(task["file"]) && (l.to_i - line).abs <= 2 }
  end

  def work(label, arm, task_id, out)
    info = JSON.parse(File.read(File.join(RESULTS, "warm-#{label}.json")))
    noted = task_id.start_with?("y")
    task = fix_tasks(info["dir"]).find { _1["id"] == task_id.tr("y", "x") }.merge("id" => task_id)
    dir, sid = copy_session(info, format("%s%s%s", label[0], arm, task_id).ljust(6, "z")[0, 6])
    Chains.review_apply(dir, [task])
    broke = !tests_pass?(dir)
    if noted
      noted_result, = claude(dir, NOTE, resume: sid)
      sid = noted_result["session_id"] || sid
    end
    prompt = "#{task['prompt']}\n\n#{SUFFIX.fetch(%w[H R S Q].include?(arm) ? 'P' : arm)}"
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result, calls, events, err, agent = claude(dir, prompt, resume: sid, hook: arm == "H", handoff: { "R" => true, "S" => :shipped, "Q" => :haiku }[arm] || false)
    fixed = File.read(File.join(dir, task["file"])).byteslice(task["offset"], task["from"].bytesize) == task["from"]
    kept = noted ? note_kept?(dir, task) : nil
    ok = broke && fixed && tests_pass?(dir) && kept != false
    w = ->(c) { c["input"].to_i + 1.25 * c["cache_write"].to_i + 0.1 * c["cache_read"].to_i + 5 * c["output"].to_i }
    steps = events.flat_map { G5P.claude_steps(_1) }
    line = { history: label, context_at_fork: info["context"], task: task_id, arm:, success: ok, why: ok ? "" : !broke ? "no test failed before" : !fixed ? "the flip is still there" : kept == false ? "CHANGES.md misses the fix" : "tests fail",
             note_kept: kept, note_reply: noted_result&.dig("result").to_s[0, 200],
             fixed_the_flip: fixed, cost_usd: result["total_cost_usd"], model_calls: calls.size, first_call: calls.first&.then(&w),
             later_calls: calls.drop(1).sum(&w), agent_calls: agent.size, agent_cost: agent.sum(&w), agent:,
             output: result.dig("usage", "output_tokens").to_i, seconds: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round,
             calls:, steps:, answer: result["result"].to_s[0, 400], stderr: err[0, 300], dir: }
    File.open(File.join(RESULTS, "#{out}.jsonl"), "a") { |f| f.flock(File::LOCK_EX); f.puts(JSON.generate(line)) }
    puts JSON.generate(line.slice(:history, :task, :arm, :success, :cost_usd, :model_calls, :agent_calls))
  end

  def fork(label, arm, task_id, out)
    info = JSON.parse(File.read(File.join(RESULTS, "warm-#{label}.json")))
    task = (case task_id[0]
            when "d" then Dir.mktmpdir { |r| Chains.discovery_tasks(ChainsRun.project(r)) }
            when "r" then Chains.read_tasks(info["dir"])
            when "m" then Chains.discovery_tasks(info["dir"], sizes: [3, 4], seed: 12, prefix: "m", exclude: ["user"])
            when "v" then JSON.parse(File.read(File.join(RESULTS, "review-tasks.json")))
            when "t" then JSON.parse(File.read(File.join(RESULTS, "test-tasks.json")))
            else ChainsRun.tasks
            end)
           .find { _1["id"] == task_id }
    prompt = "#{task['prompt']}\n\n#{SUFFIX.fetch(arm == 'H' ? 'P' : arm)}"
    clean = ChainsRun.digest(info["dir"])
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result, calls, events, err, agent = claude(info["dir"], prompt, resume: info["session_id"], fork: true, hook: arm == "H")
    ok, why = Chains.check(task, result["result"])
    w = ->(c) { c["input"].to_i + 1.25 * c["cache_write"].to_i + 0.1 * c["cache_read"].to_i + 5 * c["output"].to_i }
    steps = events.flat_map { G5P.claude_steps(_1) }
    line = { history: label, context_at_fork: info["context"], task: task_id, arm:, success: ok && ChainsRun.digest(info["dir"]) == clean,
             why:, cost_usd: result["total_cost_usd"], model_calls: calls.size, first_call: calls.first&.then(&w),
             later_calls: calls.drop(1).sum(&w), agent_calls: agent.size, agent_cost: agent.sum(&w), agent:, output: result.dig("usage", "output_tokens").to_i,
             seconds: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round, calls:, steps:,
             answer: result["result"].to_s[0, 400], stderr: err[0, 300] }
    File.open(File.join(RESULTS, "#{out}.jsonl"), "a") { |f| f.flock(File::LOCK_EX); f.puts(JSON.generate(line)) }
    puts JSON.generate(line.slice(:history, :task, :arm, :success, :cost_usd, :model_calls))
  end

  def main(argv)
    case argv
    in ["warm", label, tokens] then warm(label, Integer(tokens))
    in ["fork", label, arm, task, out] then fork(label, arm, task, out)
    in ["cut", from, label, tokens] then cut(from, label, Integer(tokens))
    in ["work", label, arm, task, out] then work(label, arm, task, out)
    else abort "usage: run.rb warm LABEL TOKENS | fork LABEL ARM TASK OUT"
    end
  end
end

Sessions.main(ARGV) if $PROGRAM_NAME == __FILE__
