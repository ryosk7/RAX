# frozen_string_literal: true

# Runs S9's tasks through one arm and appends one JSON line per task to
# results/<label>.jsonl (see PROTOCOL.md). Usage:
#   ruby -I../../core/lib run.rb rax|json [label] [task ids...]
# The model server is reached through a loopback forwarder at
# S9_BASE_URL (default http://127.0.0.1:28181/v1).

require "json"
require "net/http"
require "tmpdir"
require "rax/audit"
require "rax/loop"
require "rax/model/openai_compatible"
require "rax/session"
require_relative "checks"
require_relative "world"

module S9
  BASE_URL = ENV.fetch("S9_BASE_URL", "http://127.0.0.1:28181/v1")
  MODEL = ENV.fetch("S9_MODEL", "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_XL")
  # Fixed before the first run (PROTOCOL.md).
  OPTIONS = { "temperature" => 0, "chat_template_kwargs" => { "enable_thinking" => false } }.freeze
  MAX_MODEL_CALLS = 10
  MAX_OUTPUT_TOKENS = 1024
  JSON_SYSTEM = "You work by calling the tools you are given. When the task is done, call finish with your final " \
                "answer. A reply without a tool call is a message to the person, and the task waits for their answer."

  Result = Data.define(:task, :arm, :success, :checks, :model_calls, :input, :cached_input, :output, :statuses,
                       :unsupported, :outward, :answer, :stop, :seconds, :divergences)

  def self.text_of(value)
    value.is_a?(String) ? value : Rax::Script::Display.inspect(value, max_bytes: 4000, truncate: true)
  end

  # The RAX arm: the full loop, journal and default policy; every ask is
  # allowed and counted.
  def self.run_rax(task, root)
    world = World.new(task)
    vault = Rax::Vault.new(File.join(root, "vault"))
    session = Rax::Session.create(home: File.join(root, "home"), vault: vault)
    model = Rax::Model::OpenAICompatible.new(base_url: BASE_URL, model: MODEL)
    agent = Rax::Loop.new(journal: session.journal, keys: session.keys, model: model, tools: world.rax_tools,
                          approver: ->(_e, _m) { :allow }, max_output_tokens: MAX_OUTPUT_TOKENS, options: OPTIONS,
                          budget: Rax::Loop::Budget.new(max_model_calls: MAX_MODEL_CALLS))
    agent.start(task.fetch("prompt"))
    summary = agent.run(max_steps: MAX_MODEL_CALLS + 1)
    records = session.journal.records
    responses = records.select { |r| r["t"] == "model_response" }
    statuses = records.select { |r| r["t"] == "turn_end" }.map { |r| r["status"] }
    answer =
      if summary.status == :finished then text_of(summary.answer)
      elsif responses.last
        JSON.parse(session.journal.blobs.get(responses.last["response_ref"]).dup.force_encoding("UTF-8"))["text"]
      end
    report = Rax::Audit.replay(records, session.journal.blobs, keys: session.keys)
    usage = ->(key) { responses.sum { |r| r["usage"].fetch(key, 0) } }
    [world, answer, { model_calls: records.count { |r| r["t"] == "model_request" }, input: usage.call("input"),
                      cached_input: usage.call("cached_input"), output: usage.call("output"), statuses: statuses,
                      unsupported: statuses.count("unsupported"), stop: summary.status.to_s,
                      divergences: report.divergences.length, sid: session.sid }]
  ensure
    session&.close
  end

  # The baseline arm: the server's JSON tool calling on the same model.
  def self.run_json(task)
    world = World.new(task)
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
        # The server could not turn the model's output into a reply (for
        # example tool-call arguments that are not JSON): a failure of the arm.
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
              spec = World::METHODS.fetch([tool, method]) { raise ArgumentError, "no such tool: #{name}" }
              values = spec[1].map { |param| args.fetch(param.name) { raise ArgumentError, "missing #{param.name}" } }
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
    [world, answer, totals.merge(statuses: [], unsupported: 0, stop: stop, divergences: 0, sid: nil)]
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
    tasks = JSON.parse(File.read(File.join(__dir__, "tasks.json"))).fetch("tasks")
    tasks = tasks.select { |t| ids.include?(t["id"]) } unless ids.empty?
    results = File.join(__dir__, "results")
    Dir.mkdir(results) unless Dir.exist?(results)
    root = File.join(results, "#{label}-sessions")
    tasks.each do |task|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      world, answer, metrics = arm == "rax" ? run_rax(task, root) : run_json(task)
      checks = Checks.run(task, world, answer)
      line = { task: task["id"], arm: arm, success: checks.all?(&:first),
               failed_checks: checks.reject(&:first).map(&:last), outward: world.outward_calls,
               answer: answer.to_s[0, 500],
               seconds: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round }.merge(metrics)
      File.open(File.join(results, "#{label}.jsonl"), "a") { |f| f.puts(JSON.generate(line)) }
      puts JSON.generate(line.slice(:task, :arm, :success, :model_calls, :input, :output, :stop, :seconds))
      $stdout.flush
    end
  end
end

S9.main(ARGV) if $PROGRAM_NAME == __FILE__
