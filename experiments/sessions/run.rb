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
# Arms: P, a paragraph that asks for nothing (PLACEBO); K, run the steps that need no judging together (BATCH); H,
# P's paragraph with the PostToolUse hook of experiments/stash/hook.rb (section 24).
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
    "D" => "Do the looking up for these questions in one subagent (the Agent tool), and answer from what it reports " \
           "back; do not look up anything yourself.",
    "K" => "When the next steps do not depend on judging the output of the ones before, run them together as one " \
           "shell command or script, and print only what you need from them."
  }.freeze

  module_function

  def env = { "PATH" => [File.dirname(ChainsRun::STOCK_RUBY), File.join(ChainsRun::REPO, "bin"), ENV["PATH"]].join(File::PATH_SEPARATOR) }

  HOOK = { "PostToolUse" => [{ "matcher" => "Read|Bash", "hooks" => [{ "type" => "command",
           "command" => "#{ChainsRun::STOCK_RUBY} #{File.expand_path('../stash/hook.rb', __dir__)}" }] }] }.freeze
  
  def claude(dir, prompt, resume: nil, fork: false, hook: false)
    settings = { "autoMemoryEnabled" => false, "disableClaudeAiConnectors" => true }
    settings["hooks"] = HOOK if hook
    cmd = ["claude", "-p", prompt, "--output-format", "stream-json", "--verbose", "--model", MODEL,
           "--setting-sources", "project", "--settings", JSON.generate(settings), "--allowedTools", TOOLS.join(",")]
    cmd += ["--resume", resume] if resume
    cmd << "--fork-session" if fork
    out, err, = Open3.capture3(env, "timeout", "900", *cmd, chdir: dir)
    events = out.each_line.filter_map { JSON.parse(_1) rescue nil }
    result = events.find { _1["type"] == "result" } || {}
    main = events.reject { _1["parent_tool_use_id"] }
    calls = G5P.claude_calls(main).map { _1.transform_keys(&:to_s) }
    agent = G5P.claude_calls(events.select { _1["parent_tool_use_id"] }).map { _1.transform_keys(&:to_s) }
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

  def fork(label, arm, task_id, out)
    info = JSON.parse(File.read(File.join(RESULTS, "warm-#{label}.json")))
    task = (case task_id[0]
            when "d" then Dir.mktmpdir { |r| Chains.discovery_tasks(ChainsRun.project(r)) }
            when "r" then Chains.read_tasks(info["dir"])
            when "m" then Chains.discovery_tasks(info["dir"], sizes: [3, 4], seed: 12, prefix: "m", exclude: ["user"])
            when "v" then JSON.parse(File.read(File.join(RESULTS, "review-tasks.json")))
            when "t" then JSON.parse(File.read(File.join(RESULTS, "test-tasks.json")))
            when "v" then JSON.parse(File.read(File.join(RESULTS, "review-tasks.json")))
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
    else abort "usage: run.rb warm LABEL TOKENS | fork LABEL ARM TASK OUT"
    end
  end
end

Sessions.main(ARGV) if $PROGRAM_NAME == __FILE__
