# frozen_string_literal: true

# Runs S9's tasks through one arm of C8 (PROTOCOL.md) and appends one JSON line per task to
# results/<label>.jsonl. Usage, from the repository root:
#   ruby -Icore/lib experiments/c8/run.rb rax|json [label] [task ids...]

require "json"
require "net/http"
require "tmpdir"
require "fileutils"
require "rax/loop"
require "rax/model/openai_compatible"
require_relative "../s9/checks"
require_relative "world"

module C8
  BASE_URL = ENV.fetch("C8_BASE_URL", "http://127.0.0.1:28181/v1")
  MODEL = ENV.fetch("C8_MODEL", "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_XL")
  OPTIONS = { "temperature" => 0, "chat_template_kwargs" => { "enable_thinking" => false } }.freeze
  MAX_MODEL_CALLS = 10
  MAX_OUTPUT_TOKENS = 1024
  JSON_SYSTEM = "You work by calling the tools you are given. When the task is done, call finish with your final " \
                "answer. A reply without a tool call is a message to the person, and the task waits for their answer."

  # The world as the checks see it.
  FinalWorld = Struct.new(:files, :notes, :mail)

  def self.run_rax(task)
    root = File.realpath(Dir.mktmpdir("rax-c8-"))
    project = File.join(root, "project")
    FileUtils.mkdir_p(File.join(project, ".git"))
    session = Rax::Session.new(project: project, home: File.join(root, "home"))
    setup = session.run(world_turn(task))
    raise "the world turn failed: #{setup.text}" if setup.error

    model = Rax::Model::OpenAICompatible.new(base_url: BASE_URL, model: MODEL)
    loop = Rax::Loop.new(session: session, model: model, max_calls: MAX_MODEL_CALLS, max_output_tokens: MAX_OUTPUT_TOKENS,
                         options: OPTIONS, system: Rax::Loop::SYSTEM + "\n" + WORLD_PROMPT)
    result = loop.run(task.fetch("prompt"))
    export = session.run(EXPORT_TURN)
    path = File.join(session.store.scratch, "world.json")
    world =
      if !export.error && File.lstat(path).file?
        data = JSON.parse(File.read(path))
        FinalWorld.new(data["files"], data["notes"], data["mail"])
      else
        FinalWorld.new({}, [], [])
      end
    metrics = { model_calls: result.model_calls, input: result.usage["input"], cached_input: result.usage["cached_input"],
                output: result.usage["output"], turns: result.turns, stop: result.stop }
    [world, result.answer, metrics]
  ensure
    session&.close
    FileUtils.rm_rf(root) if root
  end

  # S9's baseline, unchanged.
  def self.run_json(task)
    world = World.for_task(task)
    messages = [{ "role" => "system", "content" => JSON_SYSTEM }, { "role" => "user", "content" => task.fetch("prompt") }]
    totals = { model_calls: 0, input: 0, cached_input: 0, output: 0 }
    answer = nil
    stop = "budget"
    MAX_MODEL_CALLS.times do
      body = OPTIONS.merge("model" => MODEL, "messages" => messages, "tools" => world.json_tools,
                           "max_tokens" => MAX_OUTPUT_TOKENS)
      begin
        reply = post(body)
      rescue ServerError => e
        totals[:model_calls] += 1
        answer = e.message
        stop = "model_error"
        break
      end
      totals[:model_calls] += 1
      usage = reply.fetch("usage", {})
      totals[:input] += usage["prompt_tokens"].to_i
      totals[:cached_input] += usage.dig("prompt_tokens_details", "cached_tokens").to_i
      totals[:output] += usage["completion_tokens"].to_i
      message = reply.dig("choices", 0, "message")
      calls = message["tool_calls"] || []
      messages << message.slice("role", "content", "tool_calls")
      if calls.empty?
        answer = message["content"].to_s
        stop = "waiting_user"
        break
      end
      finished = false
      calls.each do |call|
        name = call.dig("function", "name")
        content =
          begin
            args = JSON.parse(call.dig("function", "arguments").to_s)
            if name == "finish"
              answer = args["answer"].to_s
              finished = true
              "ok"
            else
              tool, method = name.to_s.split("_", 2)
              params = World::METHODS.fetch([tool, method]) { raise ArgumentError, "no such tool: #{name}" }.first
              values = params.map { |param| args.fetch(param) { raise ArgumentError, "missing #{param}" } }
              JSON.generate(world.call(tool, method, values))
            end
          rescue JSON::ParserError, ArgumentError, KeyError => e
            "error: #{e.message}"
          end
        messages << { "role" => "tool", "tool_call_id" => call["id"], "content" => content }
      end
      if finished
        stop = "finished"
        break
      end
    end
    [world, answer, totals.merge(turns: [], stop: stop)]
  end

  class ServerError < StandardError; end

  def self.post(body)
    uri = URI("#{BASE_URL}/chat/completions")
    response = Net::HTTP.start(uri.host, uri.port, read_timeout: 3600) do |http|
      http.post(uri.path, JSON.generate(body), "content-type" => "application/json")
    end
    raise ServerError, "the server answered #{response.code}: #{response.body[0, 300]}" unless response.code == "200"

    JSON.parse(response.body)
  end

  def self.main(argv)
    arm, label, *ids = argv
    raise ArgumentError, "arm is rax or json" unless %w[rax json].include?(arm)

    label ||= arm
    tasks = JSON.parse(File.read(File.join(__dir__, "../s9/tasks.json"))).fetch("tasks")
    tasks = tasks.select { |t| ids.include?(t["id"]) } unless ids.empty?
    results = File.join(__dir__, "results")
    FileUtils.mkdir_p(results)
    tasks.each do |task|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      world, answer, metrics = arm == "rax" ? run_rax(task) : run_json(task)
      checks = S9::Checks.run(task, world, answer)
      line = { task: task["id"], arm: arm, success: checks.all?(&:first),
               failed_checks: checks.reject(&:first).map(&:last), answer: answer.to_s[0, 500],
               seconds: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round }.merge(metrics)
      File.open(File.join(results, "#{label}.jsonl"), "a") { |f| f.puts(JSON.generate(line)) }
      puts JSON.generate(line.slice(:task, :arm, :success, :model_calls, :input, :output, :stop, :seconds))
      $stdout.flush
    end
  end
end

C8.main(ARGV) if $PROGRAM_NAME == __FILE__
