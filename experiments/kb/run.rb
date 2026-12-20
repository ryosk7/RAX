# frozen_string_literal: true

# Does an agent find a decision with fewer tokens when the decisions are Ruby in the project's session
# (.rax/decisions.rb, read with `rax ruby`) than when they are Markdown files (docs/decisions/*.md)?
# Each run is a copy of this repository at one commit: arm "md" at the commit before the decisions moved, arm "ruby" at
# the commit that moved them. Nothing else differs. Both arms have `rax ruby` set up as `rax setup claude` sets it up.
# Usage, from the repository root:
#   ruby experiments/kb/run.rb md|ruby|ruby2 LABEL MODEL REPEATS [question ids...]
# One JSON line per run goes to experiments/kb/results/LABEL.jsonl.

require "json"
require "open3"
require "tmpdir"
require "fileutils"
require_relative "../../core/lib/rax/setup"

module KB
  REPO = File.expand_path("../..", __dir__)
  COMMITS = { "md" => "d817dd5^", "ruby" => "d817dd5", "ruby2" => "b25e8d2" }.freeze
  TIMEOUT = 900
  BUDGET_USD = Float(ENV.fetch("KB_BUDGET_USD", "8"))
  TOOLS = %w[Read Glob Grep Bash].freeze
  SUFFIX = " Answer in a few lines, naming the decision ids. Do not change any file."

  # Each answer is checked against what the decisions say.
  QUESTIONS = [
    ["entry", "In this project, which decision is the latest word on how agents reach the project's Ruby session, " \
              "and what is that entry?", [/D-0027/, /rax ruby/]],
    ["keys", "Does RAX use LLM provider API keys? Which decision says so?", [/D-0007/]],
    ["jit", "Which JIT does the guest CRuby run with now, and which decision set that?", [/D-0015/, /without|no JIT|none/i]],
    ["knowledge", "Which decision says where the LLM's knowledge lives in the project, and where is it?",
     [/D-0021/, /\.rax/]],
    ["macos", "Where is RAX's macOS support verified, according to the decisions?", [/D-0016/, /GitHub Actions/i]],
    ["d0009", "Which later decisions replace part or all of D-0009?", [/D-0010/]]
  ].freeze

  def self.project(root, arm, commit = COMMITS.fetch(arm))
    project = File.join(root, "project")
    FileUtils.mkdir_p(project)
    tar, status = Open3.capture2("git", "-C", REPO, "archive", commit, binmode: true)
    raise "git archive failed" unless status.success?

    Open3.capture2("tar", "-x", "-C", project, stdin_data: tar, binmode: true)
    system("git", "init", "-q", project, exception: true)
    system("git", "-C", project, "add", "-A", exception: true)
    system("git", "-C", project, "-c", "user.name=kb", "-c", "user.email=kb@invalid", "commit", "-qm", "copy",
           exception: true)
    project
  end

  # Each tool call and what came back to the agent, as the agent saw it.
  def self.steps(events)
    results = events.select { _1["type"] == "user" }.flat_map { Array(_1.dig("message", "content")) }
                    .select { _1.is_a?(Hash) && _1["type"] == "tool_result" }.to_h { [_1["tool_use_id"], _1["content"]] }
    events.select { _1["type"] == "assistant" }.flat_map { Array(_1.dig("message", "content")) }
          .select { _1["type"] == "tool_use" }.map do |use|
      shown = results[use["id"]]
      shown = Array(shown).map { _1.is_a?(Hash) ? _1["text"].to_s : _1.to_s }.join if shown.is_a?(Array)
      { tool: use["name"], input: use["input"], result_bytes: shown.to_s.bytesize, result: shown.to_s[0, 4000] }
    end
  end

  def self.run_one(arm, model, question)
    root = File.realpath(Dir.mktmpdir("rax-kb-"))
    project = project(root, arm)
    settings = { "autoMemoryEnabled" => false, "disableClaudeAiConnectors" => true }
    Rax::Setup.claude_settings!(settings)
    cmd = ["claude", "-p", question[1] + SUFFIX, "--output-format", "stream-json", "--verbose", "--model", model,
           "--setting-sources", "project", "--no-session-persistence", "--settings", JSON.generate(settings),
           "--allowedTools", TOOLS.join(",")]
    env = { "RAX_HOME" => File.join(root, "rax-home"),
            "PATH" => "#{File.join(REPO, 'bin')}#{File::PATH_SEPARATOR}#{ENV['PATH']}" }
    out, err, status = Open3.capture3(env, "timeout", TIMEOUT.to_s, *cmd, chdir: project)
    events = out.each_line.filter_map { JSON.parse(_1) rescue nil }
    r = events.find { _1["type"] == "result" } or raise JSON::ParserError
    u = r["usage"].is_a?(Hash) ? r["usage"] : {}
    answer = r["result"].to_s
    journals = Dir.glob(File.join(root, "rax-home", "projects", "*", "journal.jsonl"))
    { question: question[0], arm:, model:, exit: status.exitstatus, is_error: r["is_error"],
      success: !r["is_error"] && question[2].all? { answer.match?(_1) },
      turns: r["num_turns"], cost_usd: r["total_cost_usd"],
      input: u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i,
      cached: u["cache_read_input_tokens"].to_i, output: u["output_tokens"].to_i,
      ruby_turns: journals.sum { |j| File.readlines(j).count { _1.match?(/"t":"turn_(end|killed)"/) } },
      steps: steps(events), answer: answer[0, 600] }
  rescue JSON::ParserError
    { question: question[0], arm:, model:, success: false, is_error: true, error: "#{out.to_s[0, 300]} #{err.to_s[0, 300]}" }
  ensure
    system("pkill", "-f", "cli.rb host #{project}") if project
    # KB_KEEP=dir keeps each run's RAX store (journal and blobs) as dir/<arm>-<question>-<n>.
    if ENV["KB_KEEP"] && root && Dir.exist?(File.join(root, "rax-home"))
      keep = File.join(ENV["KB_KEEP"], "#{arm}-#{question[0]}-#{Time.now.strftime('%H%M%S')}")
      FileUtils.mkdir_p(keep)
      FileUtils.cp_r(Dir.glob(File.join(root, "rax-home", "projects", "*")), keep)
    end
    FileUtils.rm_rf(root) if root
  end

  def self.main(argv)
    arm, label, model, repeats, *ids = argv
    raise ArgumentError, "usage: run.rb md|ruby|ruby2 LABEL MODEL REPEATS [ids]" unless COMMITS.key?(arm) && repeats

    questions = ids.empty? ? QUESTIONS : QUESTIONS.select { ids.include?(_1[0]) }
    out = File.join(__dir__, "results", "#{label}.jsonl")
    FileUtils.mkdir_p(File.dirname(out))
    spent = File.exist?(out) ? File.readlines(out).sum { JSON.parse(_1)["cost_usd"].to_f } : 0.0
    Integer(repeats).times do |rep|
      questions.each do |q|
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        line = run_one(arm, model, q).merge(rep:, seconds: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round)
        File.open(out, "a") { |f| f.puts(JSON.generate(line)) }
        puts JSON.generate(line.slice(:question, :arm, :rep, :success, :turns, :ruby_turns, :input, :output, :cost_usd).merge(shown: line[:steps].to_a.sum { _1[:result_bytes] }))
        $stdout.flush
        spent += line[:cost_usd].to_f
        abort "stopped: #{spent.round(2)} USD spent, over the budget of #{BUDGET_USD}" if spent > BUDGET_USD
      end
    end
  end
end

KB.main(ARGV) if $PROGRAM_NAME == __FILE__
