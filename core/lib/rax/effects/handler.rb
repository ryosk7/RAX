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
            message = fiber.resume(handle(request.effect))
          else
            raise ArgumentError, "the task yielded something other than an effect"
          end
        end
      end

      private

      def handle(effect)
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

        @seq += 1
        request = EffectRequest.new(cap_kind: effect.target, resource_id: effect.target, scope_digest: nil,
                                    method: effect.method, args: { "args" => payload })
        mac = Keyed.payload_mac(@keys, request)
        return @replay.result(turn: @turn, attempt: @attempt, seq: @seq, effect: effect, payload_mac: mac) if @replay

        live(effect, tool, spec.effect_class, request, payload, mac)
      end

      def live(effect, tool, effect_class, request, payload, mac)
        at = { turn: @turn, attempt: @attempt, seq: @seq }
        verdict, rule = @policy.call(effect, effect_class)
        @journal.append(:decision, **at, verdict: verdict.to_s, rule: rule)
        if verdict == :ask
          idem = Keyed.idem_key(@keys, turn: @turn, seq: @seq, request: request)
          @journal.append_durable(:approval_request, **at, payload_mac: mac, idem_key: idem)
          verdict = @approver.call(effect, mac) == :allow ? :allow : :deny
          @journal.append_durable(:approval_decision, **at, verdict: verdict.to_s)
        end
        if verdict != :allow
          message = "#{effect.target}.#{effect.method} denied (rule #{rule})"
          record_result(effect_class, at, mac, :denied, error: message)
          return EffectResult.new(status: :denied, value: nil, error: message, source: :live)
        end

        unless INTENT.fetch(effect_class) == :none
          write(INTENT.fetch(effect_class), :effect_intent,
                **at, target: effect.target, method: effect.method, payload_ref: blob(payload), payload_mac: mac,
                idem_key: Keyed.idem_key(@keys, turn: @turn, seq: @seq, request: request), class: effect_class.to_s)
        end
        run_adapter(effect, tool, effect_class, at, mac, payload)
      end

      def run_adapter(effect, tool, effect_class, at, mac, payload)
        args = Ractor.make_shareable(Value.decode(payload))
        value = tool.adapter.call(effect.method, args)
        encoded = begin
          Value.encode(value)
        rescue Value::Error => e
          message = "#{effect.target}.#{effect.method} returned #{e.message}"
          record_result(effect_class, at, mac, :error, error: message)
          return EffectResult.new(status: :error, value: nil, error: message, source: :live)
        end
        record_result(effect_class, at, mac, :ok, value: encoded)
        EffectResult.new(status: :ok, value: Value.decode(encoded), error: nil, source: :live)
      rescue AdapterError => e
        message = "#{effect.target}.#{effect.method}: #{e.message}"
        record_result(effect_class, at, mac, :error, error: message)
        EffectResult.new(status: :error, value: nil, error: message, source: :live)
      rescue StandardError => e
        # Only the class is kept: an adapter's message may carry secrets.
        message = "#{effect.target}.#{effect.method} failed (#{e.class})"
        if effect_class == :outward
          record_result(effect_class, at, mac, :unknown, error: message)
          @journal.append_durable(:needs_attention, **at, payload_mac: mac)
          raise NeedsAttention, "turn #{@turn} seq #{@seq}: #{message}; its outcome is unknown"
        end
        record_result(effect_class, at, mac, :error, error: message)
        EffectResult.new(status: :error, value: nil, error: message, source: :live)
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
