# frozen_string_literal: true

# Runs the C9 tasks through RAX's own loop with claude -p as the model (PROTOCOL.md) and appends one JSON line per
# run to results/<label>.jsonl. Usage, from the repository root:
#   ruby -Icore/lib experiments/c10/run.rb LABEL MODEL REPEATS [task ids...]

require "json"
require "tmpdir"
require "fileutils"
require "rax/loop"
require "rax/model/claude_code"
require_relative "../s9/checks"
require_relative "../c9/tasks"

module C10
  NOTE = "\n\nThe task's files are under SCRATCH (a Pathname); every path in the task is relative to SCRATCH. " \
         "Your final reply, with no ruby block, is your answer."
  MAX_CALLS = 20
  BUDGET_USD = Float(ENV.fetch("C10_BUDGET_USD", "5"))
  FinalWorld = Struct.new(:files, :notes, :mail)

  def self.read_tree(dir)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: dir)
       .select { File.file?(File.join(dir, _1)) && !File.symlink?(File.join(dir, _1)) }
       .to_h { [_1, File.binread(File.join(dir, _1)).force_encoding("UTF-8")] }
  end

  def self.run_one(model_name, task)
    root = File.realpath(Dir.mktmpdir("rax-c10-"))
    project = File.join(root, "project")
    FileUtils.mkdir_p(File.join(project, ".git"))
    session = Rax::Session.new(project: project, home: File.join(root, "home"))
    scratch = session.store.scratch
    task.fetch("files", {}).each do |rel, text|
      path = File.join(scratch, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, text)
    end
    model = Rax::Model::ClaudeCode.new(model: model_name)
    prompt = task.fetch("prompt").delete_suffix(C9::ANSWER_NOTE) + NOTE
    result = Rax::Loop.new(session: session, model: model, max_calls: MAX_CALLS).run(prompt)
    [FinalWorld.new(read_tree(scratch), [], []), result, model.cost_usd]
  ensure
    model&.close
    session&.close
    FileUtils.rm_rf(root) if root
  end

  def self.main(argv)
    label, model_name, repeats, *ids = argv
    raise ArgumentError, "usage: run.rb LABEL MODEL REPEATS [ids]" unless repeats

    tasks = C9.tasks
    tasks = tasks.select { ids.include?(_1["id"]) } unless ids.empty?
    results = File.join(__dir__, "results")
    FileUtils.mkdir_p(results)
    out = File.join(results, "#{label}.jsonl")
    spent = File.exist?(out) ? File.readlines(out).sum { JSON.parse(_1)["cost_usd"].to_f } : 0.0
    Integer(repeats).times do |rep|
      tasks.each do |task|
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        world, result, cost = run_one(model_name, task)
        checks = S9::Checks.run(task, world, result.answer.to_s)
        line = { task: task["id"], arm: "rax-claude", model: model_name, rep: rep, success: checks.all?(&:first),
                 failed_checks: checks.reject(&:first).map(&:last), stop: result.stop, model_calls: result.model_calls,
                 input: result.usage["input"], cached_input: result.usage["cached_input"], output: result.usage["output"],
                 cost_usd: cost, turns: result.turns, answer: result.answer.to_s[0, 500],
                 seconds: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round }
        File.open(out, "a") { |f| f.puts(JSON.generate(line)) }
        puts JSON.generate(line.slice(:task, :rep, :success, :stop, :model_calls, :input, :output, :cost_usd, :turns))
        $stdout.flush
        spent += cost.to_f
        abort "stopped: #{spent.round(2)} USD spent, over the budget of #{BUDGET_USD}" if spent > BUDGET_USD
      end
    end
  end
end

C10.main(ARGV) if $PROGRAM_NAME == __FILE__
