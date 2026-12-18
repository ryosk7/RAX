# frozen_string_literal: true

require "digest"
require "json"
require "rax/canonical_json"
require "rax/effects"
require "rax/keyed"
require "rax/model"
require "rax/observation"
require "rax/script"
require "rax/recovery"

module Rax
  # The agent loop (design 6.5): plain Ruby on the public parts. Each step
  # asks the model, runs the first ruby block of its answer as a turn of RAX
  # Script, journals the turn and appends its observation. Every message the
  # model sees is rebuilt from the journal (Rax::Conversation), so a session
  # can be audited and recovered from it.
  class Loop
    SessionSummary = Data.define(:status, :answer, :turns, :model_calls)

    # Session budgets (design 10), checked before each model call; nil is no
    # limit. Exceeding one suspends the session with reason "budget: ...";
    # recovery with larger budgets continues it. They are not part of the
    # session's configuration, so the person may change them.
    Budget = Data.define(:max_turns, :max_model_calls, :max_input_tokens, :max_output_tokens) do
      def initialize(max_turns: nil, max_model_calls: nil, max_input_tokens: nil, max_output_tokens: nil)
        super
      end

      # The first budget that is used up, or nil.
      def exceeded(turns:, model_calls:, usage:)
        return "turns #{turns} of #{max_turns}" if max_turns && turns >= max_turns
        return "model calls #{model_calls} of #{max_model_calls}" if max_model_calls && model_calls >= max_model_calls
        return "input tokens #{usage["input"]} of #{max_input_tokens}" if max_input_tokens && usage["input"] >= max_input_tokens
        return "output tokens #{usage["output"]} of #{max_output_tokens}" if max_output_tokens && usage["output"] >= max_output_tokens

        nil
      end
    end

    # The conventions block of the system text (design 6.3): fixed per RAX
    # version, no timestamps. Kept as text beside the code.
    CONVENTIONS = File.read(File.join(__dir__, "prompts", "conventions.md"), encoding: Encoding::UTF_8).freeze

    FENCE = /^```ruby[ \t]*\r?\n(.*?)^```[ \t]*$/m

    attr_reader :turn

    # journal: an open Rax::Journal of a new session. clock: wall clock for
    # records; monotonic: seconds for latency; sleeper: called with the
    # seconds to wait before a retry.
    def initialize(journal:, keys:, model:, tools: [], limits: Script::Limits.new, policy: Effects::DEFAULT_POLICY,
                   approver: Effects::DENY_ALL, max_output_tokens: 2048, options: {}, budget: Budget.new,
                   max_model_attempts: 3,
                   monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, sleeper: ->(s) { sleep(s) })
      @journal = journal
      @keys = keys
      @model = model
      @tools = tools
      @limits = limits
      @handler = Effects::Handler.new(keys: keys, tools: tools, journal: journal, policy: policy, approver: approver)
      @max_output_tokens = max_output_tokens
      @options = options
      @budget = budget
      @max_model_attempts = max_model_attempts
      @usage = { "input" => 0, "cached_input" => 0, "output" => 0 }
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

    # A loop over an existing session's journal, after a crash or a stop
    # (design 7.5): the state is the last committed snapshot and the
    # conversation rebuilt from the journal. An interrupted turn is aborted;
    # its outward effects without a result need the person (needs_attention,
    # resolved with Rax::Loop.resolve); until then the loop is :suspended.
    # The tools and limits must be the session's own.
    def self.recover(**options)
      loop = new(**options)
      loop.restore_from_journal
      loop
    end

    # Records the person's resolution of an effect whose outcome was
    # unknown (outcome "executed" or "not_executed"), and resumed once none
    # is left.
    def self.resolve(journal, turn:, seq:, outcome:, by:)
      raise ArgumentError, "outcome is executed or not_executed" unless %w[executed not_executed].include?(outcome)

      records = journal.records
      pending = Recovery.unresolved(records)
      unless pending.any? { |r| r["turn"] == turn && r["seq"] == seq }
        raise ArgumentError, "turn #{turn} seq #{seq} has no unresolved needs_attention"
      end

      journal.append_durable(:resolution, turn: turn, seq: seq, outcome: outcome, by: by)
      journal.append_durable(:resumed, by: by) if pending.length == 1
    end

    # Opens the session with the person's task.
    # (After a crash before the task was recorded, a recovered loop is
    # :opened and takes the task here too.)
    def start(task)
      raise ArgumentError, "the loop has started" unless %i[new opened].include?(@state)

      if @state == :new
        config = CanonicalJSON.generate(config_tree)
        @journal.append_durable(:session_open, config_digest: "sha256:#{Digest::SHA256.hexdigest(config)}",
                                               config_ref: @journal.blobs.put(config))
      end
      user(task)
    rescue JournalFailure
      @state = :suspended
    end

    # The person's answer to a message (after :waiting_user).
    def reply(text)
      raise ArgumentError, "the loop is not waiting for the person" unless @state == :waiting_user

      user(text)
    rescue JournalFailure
      @state = :suspended
    end

    attr_reader :state

    # One model call and, when the answer has a ruby block, one turn.
    # Returns :continue, :finished, :waiting_user or :suspended.
    # A journal failure suspends the loop at once without writing more
    # (design 7.3): recovery continues from what is on disk.
    def step
      raise ArgumentError, "the loop is #{@state}" unless @state == :ready

      if @pending_code
        code, extra = @pending_code
        @pending_code = nil
      else
        response = ask
        return @state = :suspended unless response

        @messages << { "role" => "assistant", "content" => response.text }
        blocks = response.text.scan(FENCE).map(&:first)
        return @state = :waiting_user if blocks.empty?

        code = blocks.first
        extra = blocks.length - 1
      end
      @state = run_turn(code, extra_blocks: extra)
      @state == :ready ? :continue : @state
    rescue JournalFailure
      @state = :suspended
    end

    # Steps until the task finishes, waits for the person or is suspended,
    # or max_steps model calls were made.
    def run(max_steps:)
      max_steps.times do
        break unless @state == :ready && step == :continue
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
      exceeded = @budget.exceeded(turns: @turn, model_calls: @model_calls, usage: @usage)
      if exceeded
        @journal.append_durable(:suspended, reason: "budget: #{exceeded}")
        return nil
      end

      request = self.request
      request_ref = @journal.blobs.put(request.canonical)
      1.upto(@max_model_attempts) do |attempt|
        @journal.append_durable(:model_request, attempt: attempt, request_ref: request_ref, adapter: @model.name)
        @model_calls += 1
        started = @monotonic.call
        begin
          response = @model.complete(request)
        rescue ModelError => e
          @journal.append_durable(:model_error, attempt: attempt, kind: e.kind.to_s, error_ref: @journal.blobs.put(e.message))
          if e.kind == :invalid || attempt == @max_model_attempts
            @journal.append_durable(:suspended, reason: "model #{e.kind}")
            return nil
          end

          @sleeper.call(2**(attempt - 1))
          next
        end
        latency = ((@monotonic.call - started) * 1000).round
        @usage.each_key { |key| @usage[key] += response.usage.fetch(key, 0) }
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
      rescue NeedsAttention, Divergence => e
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
      end_turn(outcome, attempt, extra_blocks)
      if outcome.status == :ok
        changes = Script::Changes.between(before, state.locals, state.functions, max_nodes: @limits.max_value_nodes)
        lines = CanonicalJSON.generate(changes.map { |change| Observation.change_line(change) })
        @snapshot = snapshot
        @journal.append_durable(:turn_commit, turn: @turn, attempt: attempt, snapshot_ref: @journal.blobs.put(snapshot),
                                              snapshot_digest: "sha256:#{Digest::SHA256.hexdigest(snapshot)}",
                                              changes_ref: @journal.blobs.put(lines))
      else
        @journal.append_durable(:abort, turn: @turn, attempt: attempt, reason: outcome.status.to_s)
      end
      observe(attempt)
      return :ready unless outcome.status == :ok && outcome.finished

      @answer = outcome.value
      :finished
    end

    def budget_outcome(outcome, message)
      error = Script::BudgetExceeded.new(message, line: 1)
      outcome.with(status: :budget, value: nil, error: Script::Render.error("", error).lines.first.to_s.chomp,
                   finished: false)
    end

    def end_turn(outcome, attempt, extra_blocks)
      fields = { turn: @turn, attempt: attempt, status: outcome.status.to_s, steps: outcome.steps,
                 effects: outcome.effects, output_ref: @journal.blobs.put(outcome.output),
                 output_truncated: outcome.output_truncated, finished: outcome.finished, extra_blocks: extra_blocks }
      if outcome.status == :ok
        fields[:shown_ref] = @journal.blobs.put(Observation.shown(outcome.value))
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

    # The observation is rendered from the journal alone, as recovery
    # renders it (design 6.4).
    def observe(attempt)
      text = Conversation.observation(@journal.records, @journal.blobs, keys: @keys, turn: @turn, attempt: attempt)
      @journal.append_durable(:observation, turn: @turn, content_ref: @journal.blobs.put(text))
      @messages << { "role" => "user", "content" => text }
    end

    # What a session is configured with; recovery and replay take the tools'
    # manifests and the limits from it.
    def config_tree
      { "tools" => Effects.manifest(@tools), "limits" => @limits.to_h.transform_keys(&:to_s),
        "max_output_tokens" => @max_output_tokens, "options" => @options }
    end

    # Used by Loop.recover.
    def restore_from_journal
      records = @journal.records
      open = records.find { |r| r["t"] == "session_open" }
      return @state = :new unless open # the crash came before the session was opened

      config = Conversation.text(@journal.blobs, open.fetch("config_ref"))
      raise ArgumentError, "the tools, limits or options differ from the session's" unless config == CanonicalJSON.generate(config_tree)

      return @state = :opened unless records.any? { |r| r["t"] == "user_message" }

      Recovery.interrupt_open_turn!(@journal, records)
      records = @journal.records
      @turn = records.select { |r| r["t"] == "turn_begin" }.map { |r| r["turn"] }.max || 0
      @model_calls = records.count { |r| r["t"] == "model_request" }
      records.each do |record|
        next unless record["t"] == "model_response"

        @usage.each_key { |key| @usage[key] += record["usage"].fetch(key, 0) }
      end
      commit = records.reverse.find { |r| r["t"] == "turn_commit" }
      @snapshot = Conversation.text(@journal.blobs, commit["snapshot_ref"]) if commit
      unless Recovery.unresolved(records).empty?
        @journal.append_durable(:suspended, reason: "needs_attention") unless records.last["t"] == "suspended"
        @messages = Conversation.current(records, @journal.blobs)
        return @state = :suspended
      end

      Recovery.observe_missing!(@journal, records, @keys)
      @journal.append_durable(:recovered, from_turn: @turn)
      records = @journal.records
      @messages = Conversation.current(records, @journal.blobs)
      @state = :ready
      last_end = records.reverse.find { |r| r["t"] == "turn_end" }
      if last_end && last_end["finished"] && last_end["turn"] == @turn &&
         records.any? { |r| r["t"] == "turn_commit" && r["turn"] == @turn }
        @answer = Script::Snapshot.decode_value(Conversation.text(@journal.blobs, last_end["value_ref"]), limits: @limits)
        return @state = :finished
      end
      last = @messages.last
      return unless last && last["role"] == "assistant"

      blocks = last["content"].scan(FENCE).map(&:first)
      response_at = records.rindex { |r| r["t"] == "model_response" }
      ran = records[response_at..].any? { |r| r["t"] == "turn_begin" }
      if blocks.empty? || ran
        @state = :waiting_user
      else
        @pending_code = [blocks.first, blocks.length - 1]
      end
    end
    public :restore_from_journal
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
      records.each_index.select { |i| records[i]["t"] == "model_request" && records[i]["attempt"] == 1 }.map do |i|
        current(records[0...i], blobs)
      end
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

    # The observation of a finished, failed or interrupted turn, rendered
    # from its records alone (design 6.4); the live loop and recovery both
    # use it, so they cannot differ.
    def self.observation(records, blobs, keys:, turn:, attempt:)
      mine = records.select { |r| r["turn"] == turn && r["attempt"] == attempt }
      ended = mine.find { |r| r["t"] == "turn_end" }
      commit = mine.find { |r| r["t"] == "turn_commit" }
      effects = Recovery.effect_lines(records, turn, attempt)
      note = nil
      parts =
        if ended
          extra = ended["extra_blocks"].to_i
          note = "(only the first ruby block ran; #{extra} more #{extra == 1 ? "was" : "were"} ignored)" if extra.positive?
          status = ended["status"].to_sym
          Observation::Parts.new(
            status: status, steps: ended["steps"], effects: ended["effects"], finished: ended["finished"] && !commit.nil?,
            shown: ended["shown_ref"] && text(blobs, ended["shown_ref"]),
            error: ended["error_ref"] && text(blobs, ended["error_ref"]), output: text(blobs, ended["output_ref"]),
            output_truncated: ended["output_truncated"], changes: commit ? JSON.parse(text(blobs, commit["changes_ref"])) : []
          )
        else
          reason = mine.find { |r| r["t"] == "abort" }&.fetch("reason") || "unknown"
          Observation::Parts.new(
            status: :aborted, steps: 0, effects: effects.length, finished: false, shown: nil,
            error: "turn #{turn} was interrupted (#{reason}); its changes to variables and functions were dropped, and " \
                   "the effects listed below had already happened as shown",
            output: "", output_truncated: false, changes: []
          )
        end
      Observation.render_parts(keys: keys, turn: turn, attempt: attempt, parts: parts, effects: effects, note: note)
    end

    # Every message so far, in order.
    def self.current(records, blobs)
      messages = []
      records.each do |record|
        case record["t"]
        when "user_message" then messages << { "role" => "user", "content" => text(blobs, record["text_ref"]) }
        when "model_response"
          messages << { "role" => "assistant", "content" => JSON.parse(text(blobs, record["response_ref"])).fetch("text") }
        when "observation" then messages << { "role" => "user", "content" => text(blobs, record["content_ref"]) }
        end
      end
      messages
    end

    def self.text(blobs, name)
      blobs.get(name).dup.force_encoding(Encoding::UTF_8)
    end
  end
end
