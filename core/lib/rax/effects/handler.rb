# frozen_string_literal: true

require "rax/canonical_json"

module Rax
  module Effects
    # The trusted centre (design 4.3): runs a task in a Fiber and handles every
    # effect it performs, in this order: validate, canonicalize, replay check,
    # policy (and approval), journal the intent, run the adapter, journal the
    # result, resume. It is the only code that writes effect records and the
    # only code that calls adapters.
    #
    # Live mode needs a journal. Replay mode (replay: a Recording) writes
    # nothing and calls no adapter: each effect gets its recorded result
    # after its payload_mac is checked against the recording.
    class Handler
      # The journal records each effect class writes, and which are durable
      # (design 4.4, the only statement of it).
      INTENT = { recorded: :none, read: :append, outward: :durable }.freeze
      RESULT = { recorded: :append, read: :append, outward: :durable }.freeze

      def initialize(keys:, tools:, journal: nil, policy: DEFAULT_POLICY, approver: DENY_ALL, replay: nil)
        raise ArgumentError, "live mode needs a journal" if journal.nil? && replay.nil?
        raise ArgumentError, "replay mode writes no journal" if journal && replay

        @keys = keys
        @tools = tools.to_h { |tool| [tool.target, tool] }.freeze
        @journal = journal
        @policy = policy
        @approver = approver
        @replay = replay
      end

      # Runs the block as the task of turn/attempt and returns its value.
      # Exceptions from the block propagate; Divergence and NeedsAttention
      # are raised here, outside the task, which is abandoned.
      def run(turn:, attempt:, &block)
        raise ArgumentError, "run needs a block" unless block

        token = Object.new
        @turn = turn
        @attempt = attempt
        @seq = 0
        fiber = Fiber.new do
          Thread.current[TASK_KEY] = token
          [:done, block.call]
        end
        message = fiber.resume
        loop do
          case message
          in [:done, value]
            @replay&.finish!(turn: turn, attempt: attempt, performed: @seq)
            return value
          in Request => request if request.task.equal?(token)
            message = fiber.resume(handle_request(request.effect))
          else
            raise ArgumentError, "the task yielded something other than an effect"
          end
        end
      end

      private

      # One effect, or a Batch from concurrently (design 4.5).
      # A batch is prepared in order (validation, policy, approvals,
      # intents), its adapters run on threads, and its results are journaled
      # in order, so the journal never depends on timing.
      def handle_request(effects)
        return finish(prepare(effects, nil)) unless effects.is_a?(Batch)

        prepared = effects.effects.zip(effects.positions).map { |effect, position| prepare(effect, [position]) }
        threads = prepared.map do |item|
          next unless item.is_a?(Pending)

          Thread.new(item) { |pending| run_adapter(pending) }.tap { |t| t.report_on_exception = false }
        end
        outcomes = threads.map { |thread| thread&.value }
        unknown = nil
        results = prepared.each_with_index.map do |item, i|
          next item unless item.is_a?(Pending)

          finish(item, outcomes[i])
        rescue NeedsAttention => e
          unknown ||= e
          EffectResult.new(status: :error, value: nil, error: e.message, source: :live)
        end
        raise unknown if unknown

        results
      end

      # An effect past validation, policy and its intent, waiting for its
      # adapter.
      Pending = Data.define(:effect, :tool, :effect_class, :at, :mac, :payload)

      # Returns an EffectResult (invalid, replayed or denied) or a Pending.
      def prepare(effect, path)
        tool = @tools[effect.target]
        return failure("undefined target '#{effect.target}'") unless tool

        spec = tool.specs[effect.method]
        return failure("undefined method '#{effect.method}' for #{effect.target}") unless spec
        unless spec.arity.cover?(effect.args.length)
          return failure("wrong number of arguments for #{effect.target}.#{effect.method} " \
                         "(given #{effect.args.length}, expected #{arity_text(spec.arity)})")
        end

        payload = begin
          Value.encode(effect.args)
        rescue Value::Error => e
          return failure("#{effect.target}.#{effect.method}: argument #{e.message}")
        end
        problem = spec.check(effect.args)
        return failure("#{effect.target}.#{effect.method}: #{problem}") if problem

        @seq += 1
        request = EffectRequest.new(cap_kind: effect.target, resource_id: effect.target, scope_digest: nil,
                                    method: effect.method, args: { "args" => payload })
        mac = Keyed.payload_mac(@keys, request)
        return @replay.result(turn: @turn, attempt: @attempt, seq: @seq, effect: effect, payload_mac: mac) if @replay

        at = { turn: @turn, attempt: @attempt, seq: @seq }
        at[:path] = path if path
        authorize(effect, tool, spec.effect_class, request, payload, mac, at)
      end

      def authorize(effect, tool, effect_class, request, payload, mac, at)
        verdict, rule = @policy.call(effect, effect_class)
        @journal.append(:decision, **at, target: effect.target, method: effect.method, verdict: verdict.to_s, rule: rule)
        if verdict == :ask
          idem = Keyed.idem_key(@keys, turn: @turn, seq: at[:seq], request: request)
          @journal.append_durable(:approval_request, **at, payload_mac: mac, idem_key: idem)
          # An approver answers :allow, :deny, or [verdict, comment];
          # anything else denies.
          answer = @approver.call(effect, mac)
          answer, comment = answer if answer.is_a?(Array)
          verdict = answer == :allow ? :allow : :deny
          decision = { verdict: verdict.to_s }
          decision[:comment_ref] = @journal.blobs.put(comment.to_s) if comment.is_a?(String) && !comment.empty?
          @journal.append_durable(:approval_decision, **at, **decision)
        end
        if verdict != :allow
          message = "#{effect.target}.#{effect.method} denied (rule #{rule})"
          record_result(effect_class, at, mac, :denied, error: message)
          return EffectResult.new(status: :denied, value: nil, error: message, source: :live)
        end

        unless INTENT.fetch(effect_class) == :none
          write(INTENT.fetch(effect_class), :effect_intent,
                **at, target: effect.target, method: effect.method, payload_ref: blob(payload), payload_mac: mac,
                idem_key: Keyed.idem_key(@keys, turn: @turn, seq: at[:seq], request: request), class: effect_class.to_s)
        end
        Pending.new(effect: effect, tool: tool, effect_class: effect_class, at: at, mac: mac, payload: payload)
      end

      # Runs the adapter; never raises. Returns [:value, v], [:refused, message]
      # or [:failed, exception class name]. Safe on a helper thread: it
      # touches no journal.
      def run_adapter(pending)
        args = Ractor.make_shareable(Value.decode(pending.payload))
        [:value, pending.tool.adapter.call(pending.effect.method, args)]
      rescue AdapterError => e
        [:refused, e.message]
      rescue StandardError => e
        [:failed, e.class.name]
      end

      # Journals the result of a Pending and returns the EffectResult.
      def finish(item, outcome = nil)
        return item unless item.is_a?(Pending)

        outcome ||= run_adapter(item)
        effect = item.effect
        name = "#{effect.target}.#{effect.method}"
        kind, detail = outcome
        if kind == :value
          begin
            encoded = Value.encode(detail)
          rescue Value::Error => e
            # The effect happened; its result cannot be kept.
            return unknown!(item, "#{name} returned #{e.message}") if item.effect_class == :outward

            return error!(item, "#{name} returned #{e.message}")
          end
          record_result(item.effect_class, item.at, item.mac, :ok, value: encoded)
          return EffectResult.new(status: :ok, value: Value.decode(encoded), error: nil, source: :live)
        end
        return error!(item, "#{name}: #{detail}") if kind == :refused

        # Only the class is kept: an adapter's message may carry secrets.
        message = "#{name} failed (#{detail})"
        item.effect_class == :outward ? unknown!(item, message) : error!(item, message)
      end

      def error!(item, message)
        record_result(item.effect_class, item.at, item.mac, :error, error: message)
        EffectResult.new(status: :error, value: nil, error: message, source: :live)
      end

      def unknown!(item, message)
        record_result(item.effect_class, item.at, item.mac, :unknown, error: message)
        @journal.append_durable(:needs_attention, **item.at, payload_mac: item.mac)
        raise NeedsAttention, "turn #{@turn} seq #{item.at[:seq]}: #{message}; its outcome is unknown"
      end

      def record_result(effect_class, at, mac, status, value: nil, error: nil)
        fields = { **at, status: status.to_s, payload_mac: mac }
        fields[:value_ref] = blob(value) if status == :ok
        fields[:error_ref] = @journal.blobs.put(error) if error
        write(RESULT.fetch(effect_class), :effect_result, **fields)
      end

      def write(durability, type, **fields)
        durability == :durable ? @journal.append_durable(type, **fields) : @journal.append(type, **fields)
      end

      def blob(tree)
        @journal.blobs.put(CanonicalJSON.generate(tree))
      end

      def failure(message)
        EffectResult.new(status: :error, value: nil, error: message, source: :live)
      end

      def arity_text(range)
        range.min == range.max ? range.min.to_s : "#{range.min}..#{range.max}"
      end
    end
  end
end
