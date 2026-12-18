# frozen_string_literal: true

require "digest"
require "json"
require "rax/canonical_json"
require "rax/effects"
require "rax/keyed"
require "rax/model"
require "rax/observation"
require "rax/script"

module Rax
  # The agent loop (design 6.5): plain Ruby on the public parts. Each step
  # asks the model, runs the first ruby block of its answer as a turn of RAX
  # Script, journals the turn and appends its observation. Every message the
  # model sees is rebuilt from the journal (Rax::Conversation), so a session
  # can be audited and recovered from it.
  class Loop
    SessionSummary = Data.define(:status, :answer, :turns, :model_calls)

    # The conventions block of the system text (design 6.3): fixed per RAX
    # version, no timestamps. Kept as text beside the code.
    CONVENTIONS = File.read(File.join(__dir__, "prompts", "conventions.md"), encoding: Encoding::UTF_8).freeze

    FENCE = /^```ruby[ \t]*\r?\n(.*?)^```[ \t]*$/m
    MAX_MODEL_ATTEMPTS = 3

    attr_reader :turn

    # journal: an open Rax::Journal of a new session. clock: wall clock for
    # records; monotonic: seconds for latency; sleeper: called with the
    # seconds to wait before a retry.
    def initialize(journal:, keys:, model:, tools: [], limits: Script::Limits.new, policy: Effects::DEFAULT_POLICY,
                   approver: Effects::DENY_ALL, max_output_tokens: 2048, options: {},
                   monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, sleeper: ->(s) { sleep(s) })
      @journal = journal
      @keys = keys
      @model = model
      @tools = tools
      @limits = limits
      @handler = Effects::Handler.new(keys: keys, tools: tools, journal: journal, policy: policy, approver: approver)
      @max_output_tokens = max_output_tokens
      @options = options
      @monotonic = monotonic
      @sleeper = sleeper
      @system = Conversation.system_text(tools)
      @messages = []
      @snapshot = Script::Snapshot.encode(locals: {}, functions: {})
      @turn = 0
      @model_calls = 0
      @answer = nil
      @state = :new
    end

    # Opens the session with the person's task.
    def start(task)
      raise ArgumentError, "the loop has started" unless @state == :new

      config = { "tools" => @tools.map { |t| [t.target, t.specs.keys.sort] }.sort, "limits" => limits_tree,
                 "model" => @model.name, "max_output_tokens" => @max_output_tokens, "options" => @options }
      @journal.append_durable(:session_open, config_digest: "sha256:#{Digest::SHA256.hexdigest(CanonicalJSON.generate(config))}")
      user(task)
    end

    # The person's answer to a message (after :waiting_user).
    def reply(text)
      raise ArgumentError, "the loop is not waiting for the person" unless @state == :waiting_user

      user(text)
    end

    # One model call and, when the answer has a ruby block, one turn.
    # Returns :continue, :finished, :waiting_user or :suspended.
    def step
      raise ArgumentError, "the loop is #{@state}" unless @state == :ready

      response = ask
      return @state = :suspended unless response

      @messages << { "role" => "assistant", "content" => response.text }
      blocks = response.text.scan(FENCE).map(&:first)
      return @state = :waiting_user if blocks.empty?

      @state = run_turn(blocks.first, extra_blocks: blocks.length - 1)
      @state == :ready ? :continue : @state
    end

    # Steps until the task finishes, waits for the person or is suspended,
    # or max_steps model calls were made.
    def run(max_steps:)
      max_steps.times do
        break unless step == :continue
      end
      SessionSummary.new(status: @state, answer: @answer, turns: @turn, model_calls: @model_calls)
    end

    private

    def user(text)
      raise ArgumentError, "a message is a String" unless text.is_a?(String)

      @journal.append_durable(:user_message, text_ref: @journal.blobs.put(text))
      @messages << { "role" => "user", "content" => text }
      @state = :ready
    end

    def request
      ModelRequest.new(system: @system, messages: @messages.map(&:dup), max_output_tokens: @max_output_tokens,
                       stop: [], options: @options)
    end

    # Calls the model, retrying transient failures; each attempt is its own
    # model_request record. Returns nil when the session must suspend.
    def ask
      request = self.request
      request_ref = @journal.blobs.put(request.canonical)
      1.upto(MAX_MODEL_ATTEMPTS) do |attempt|
        @journal.append_durable(:model_request, attempt: attempt, request_ref: request_ref, adapter: @model.name)
        @model_calls += 1
        started = @monotonic.call
        begin
          response = @model.complete(request)
        rescue ModelError => e
          @journal.append_durable(:model_error, attempt: attempt, kind: e.kind.to_s, error_ref: @journal.blobs.put(e.message))
          if e.kind == :invalid || attempt == MAX_MODEL_ATTEMPTS
            @journal.append_durable(:suspended, reason: "model #{e.kind}")
            return nil
          end

          @sleeper.call(2**(attempt - 1))
          next
        end
        latency = ((@monotonic.call - started) * 1000).round
        @journal.append_durable(:model_response, response_ref: @journal.blobs.put(CanonicalJSON.generate(response.to_record)),
                                                 finish_reason: response.finish_reason, usage: response.usage,
                                                 latency_ms: latency)
        return response
      end
    end

    def run_turn(code, extra_blocks:)
      @turn += 1
      attempt = 1
      @journal.append_durable(:turn_begin, turn: @turn, attempt: attempt, code_ref: @journal.blobs.put(code),
                                           code_digest: Keyed.code_digest(@keys, code))
      state = Script::Snapshot.decode(@snapshot, limits: @limits)
      before = Script::Changes.capture(state.locals, state.functions, max_nodes: @limits.max_value_nodes)
      outcome = begin
        @handler.run(turn: @turn, attempt: attempt) do
          Script.run(code, locals: state.locals, functions: state.functions, limits: @limits, tools: @tools)
        end
      rescue NeedsAttention, Effects::Divergence => e
        @journal.append_durable(:abort, turn: @turn, attempt: attempt, reason: e.class.name)
        @journal.append_durable(:suspended, reason: e.message[0, 500])
        return :suspended
      end
      changes = []
      if outcome.status == :ok
        snapshot = begin
          Script::Snapshot.encode(locals: state.locals, functions: state.functions, max_nodes: @limits.max_value_nodes)
        rescue Script::Snapshot::Error => e
          outcome = budget_outcome(outcome, "the environment cannot be kept: #{e.message}")
          nil
        end
      end
      end_turn(outcome, attempt)
      if outcome.status == :ok
        changes = Script::Changes.between(before, state.locals, state.functions, max_nodes: @limits.max_value_nodes)
        @snapshot = snapshot
        @journal.append_durable(:turn_commit, turn: @turn, attempt: attempt, snapshot_ref: @journal.blobs.put(snapshot),
                                              snapshot_digest: "sha256:#{Digest::SHA256.hexdigest(snapshot)}")
      else
        @journal.append_durable(:abort, turn: @turn, attempt: attempt, reason: outcome.status.to_s)
      end
      observe(outcome, attempt, changes, extra_blocks)
      return :ready unless outcome.status == :ok && outcome.finished

      @answer = outcome.value
      :finished
    end

    def budget_outcome(outcome, message)
      error = Script::BudgetExceeded.new(message, line: 1)
      outcome.with(status: :budget, value: nil, error: Script::Render.error("", error).lines.first.to_s.chomp,
                   finished: false)
    end

    def end_turn(outcome, attempt)
      fields = { turn: @turn, attempt: attempt, status: outcome.status.to_s, steps: outcome.steps,
                 effects: outcome.effects, output_ref: @journal.blobs.put(outcome.output) }
      if outcome.status == :ok
        text = begin
          Script::Snapshot.value_text(outcome.value, max_nodes: @limits.max_value_nodes).first
        rescue Script::Snapshot::Error
          CanonicalJSON.generate({ "inspect" => Script::Display.inspect(outcome.value, max_bytes: 10_000, truncate: true) })
        end
        fields[:value_ref] = @journal.blobs.put(text)
      else
        fields[:error_ref] = @journal.blobs.put(outcome.error.to_s)
      end
      @journal.append(:turn_end, **fields)
    end

    def observe(outcome, attempt, changes, extra_blocks)
      text = Observation.render(keys: @keys, turn: @turn, attempt: attempt, outcome: outcome, changes: changes,
                                effects: Conversation.effect_lines(@journal.records, turn: @turn, attempt: attempt))
      if extra_blocks.positive?
        text += "\n(only the first ruby block ran; #{extra_blocks} more #{extra_blocks == 1 ? "was" : "were"} ignored)"
      end
      @journal.append(:observation, turn: @turn, content_ref: @journal.blobs.put(text))
      @messages << { "role" => "user", "content" => text }
    end

    def limits_tree
      @limits.to_h.transform_keys(&:to_s).transform_values { |v| v.is_a?(Float) ? v.to_s : v }
    end
  end

  # The conversation as the journal records it (design 6.3, S8 acceptance
  # 2): what the loop sent the model, rebuilt from records and blobs only.
  module Conversation
    # The system text: conventions, then the capability index.
    def self.system_text(tools)
      index = tools.sort_by(&:target).map do |tool|
        name = tool.target.delete_prefix("tool:")
        tool.specs.sort.map { |method, spec| "#{name}.#{spec.signature(method)}" }.join("\n")
      end
      index_text = index.empty? ? "(no capabilities are granted)" : index.join("\n")
      "#{Loop::CONVENTIONS}\nCapabilities:\n#{index_text}\n"
    end

    # The messages before each model request, in order: user messages,
    # model responses and observations, as the loop appended them.
    def self.messages(records, blobs)
      messages = []
      requests = []
      records.each do |record|
        case record["t"]
        when "user_message" then messages << { "role" => "user", "content" => text(blobs, record["text_ref"]) }
        when "model_request" then requests << messages.map(&:dup) if record["attempt"] == 1
        when "model_response"
          response = JSON.parse(text(blobs, record["response_ref"]))
          messages << { "role" => "assistant", "content" => response.fetch("text") }
        when "observation" then messages << { "role" => "user", "content" => text(blobs, record["content_ref"]) }
        end
      end
      requests
    end

    # The effect lines of a turn for its observation: sequence number,
    # capability and method, status, and the rule of a denial.
    def self.effect_lines(records, turn:, attempt:)
      mine = records.select { |r| r["turn"] == turn && r["attempt"] == attempt }
      decisions = mine.select { |r| r["t"] == "decision" }.to_h { |r| [r["seq"], r] }
      mine.select { |r| r["t"] == "effect_result" }.map do |result|
        decision = decisions[result["seq"]] || {}
        name = "#{decision["target"].to_s.delete_prefix("tool:")}.#{decision["method"]}"
        note = result["status"] == "denied" ? "rule=#{decision["rule"]}" : nil
        Observation::EffectLine.new(seq: result["seq"], name: name, status: result["status"], note: note)
      end
    end

    def self.text(blobs, name)
      blobs.get(name).dup.force_encoding(Encoding::UTF_8)
    end
    private_class_method :text
  end
end
