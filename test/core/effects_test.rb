# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "rax/effects"
require "rax/journal"

module Rax
  class EffectsTest < Minitest::Test
    KEYS = SessionKeys.generate
    CLOCK = -> { Time.utc(2026, 12, 18, 1, 2, 3.25r) }

    # A journal that remembers which records were made durable.
    class RecordingJournal < Journal
      attr_reader :durable

      def initialize(...)
        super
        @durable = []
      end

      def append_durable(type, **fields)
        @durable << type.to_s
        super
      end
    end

    class FakeAdapter
      attr_reader :calls

      def initialize(&behaviour)
        @calls = []
        @behaviour = behaviour
      end

      def call(method, args)
        @calls << [method, args]
        @behaviour.call(method, args)
      end
    end

    def setup
      @dir = Dir.mktmpdir
      @journal = RecordingJournal.open(@dir, sid: "s1", keys: KEYS, clock: CLOCK)
      @notes_adapter = FakeAdapter.new do |method, args|
        case method
        when "list" then ["buy milk", "call mom"]
        when "write" then { ok: true, size: args[0].length }
        when "boom" then raise IOError, "token sk-SECRET leaked"
        when "refuse" then raise AdapterError, "quota exceeded"
        when "bad" then Object.new
        end
      end
      @notes = Effects::Tool.new(
        target: "tool:notes",
        specs: { "list" => Effects::MethodSpec.new(effect_class: :read, arity: 0..0),
                 "write" => Effects::MethodSpec.new(effect_class: :outward, arity: 1..1),
                 "boom" => Effects::MethodSpec.new(effect_class: :outward, arity: 0..0),
                 "refuse" => Effects::MethodSpec.new(effect_class: :read, arity: 0..0),
                 "bad" => Effects::MethodSpec.new(effect_class: :read, arity: 0..0) },
        adapter: @notes_adapter,
      )
      @tools = [@notes, Effects.clock_tool(CLOCK), Effects.random_tool(Random.new(1))]
    end

    def teardown
      @journal.close
      FileUtils.remove_entry(@dir)
    end

    def handler(approver: ->(_e, _m) { :allow }, **options)
      Effects::Handler.new(keys: KEYS, tools: @tools, journal: @journal, approver: approver, **options)
    end

    def effect(target, method, *args)
      Effect.new(target: target, method: method, args: args)
    end

    def task
      lambda do
        list = Rax.perform(effect("tool:notes", "list"))
        now = Rax.perform(effect("clock", "now"))
        written = Rax.perform(effect("tool:notes", "write", "note #{list.length}"))
        [list, now, written, Rax.perform(effect("random", "rand", 100))]
      end
    end

    def types
      @journal.records.map { |r| r["t"] }
    end

    # Acceptance 1: read, recorded and outward effects produce the records
    # of design 7.2 in order, with the durability of design 4.4.
    def test_effects_are_journaled_in_order_with_their_durability
      value = handler.run(turn: 1, attempt: 1, &task)
      assert_equal [["buy milk", "call mom"], "2026-12-18T01:02:03.250Z", { ok: true, size: 6 }], value[0, 3]
      assert_kind_of Integer, value[3]
      assert_equal %w[decision effect_intent effect_result
                      decision effect_result
                      decision approval_request approval_decision effect_intent effect_result
                      decision effect_result], types
      assert_equal %w[approval_request approval_decision effect_intent effect_result], @journal.durable
      results = @journal.records.select { |r| r["t"] == "effect_result" }
      assert_equal [1, 2, 3, 4], results.map { |r| r["seq"] }
      intent = @journal.records.find { |r| r["t"] == "effect_intent" && r["seq"] == 3 }
      assert_equal %w[tool:notes write outward], intent.values_at("target", "method", "class")
      assert_match(/\Aik_/, intent["idem_key"])
      assert_equal intent["payload_mac"], results[2]["payload_mac"]
    end

    # Acceptance 2: replay returns the recorded results and calls no adapter.
    def test_replay_returns_recorded_results_without_adapters
      live = handler.run(turn: 1, attempt: 1, &task)
      calls = @notes_adapter.calls.length
      exploding = Effects::Tool.new(target: "random", specs: Effects.random_tool.specs,
                                    adapter: ->(*) { flunk "an adapter ran in replay" })
      @tools = [@notes, Effects.clock_tool(-> { flunk "the clock ran in replay" }), exploding]
      recording = Effects::Recording.from_journal(@journal.records, @journal.blobs, turn: 1, attempt: 1)
      before = @journal.records.length
      replayed = Effects::Handler.new(keys: KEYS, tools: @tools, replay: recording).run(turn: 1, attempt: 1, &task)
      assert_equal live, replayed
      assert_equal calls, @notes_adapter.calls.length
      assert_equal before, @journal.records.length, "replay writes nothing"
    end

    # Acceptance 3: a changed request in replay is a divergence that names
    # turn and seq and no value.
    def test_a_changed_request_in_replay_is_a_divergence
      handler.run(turn: 2, attempt: 1, &task)
      recording = Effects::Recording.from_journal(@journal.records, @journal.blobs, turn: 2, attempt: 1)
      replay = Effects::Handler.new(keys: KEYS, tools: @tools, replay: recording)
      error = assert_raises(Divergence) do
        replay.run(turn: 2, attempt: 1) do
          Rax.perform(effect("tool:notes", "list"))
          Rax.perform(effect("clock", "now"))
          Rax.perform(effect("tool:notes", "write", "secret text"))
        end
      end
      assert_includes error.message, "turn 2 attempt 1 seq 3"
      assert_includes error.message, "payload_mac"
      refute_includes error.message, "secret"
    end

    def test_replay_that_performs_fewer_or_more_effects_diverges
      handler.run(turn: 1, attempt: 1, &task)
      recording = -> { Effects::Recording.from_journal(@journal.records, @journal.blobs, turn: 1, attempt: 1) }
      fewer = assert_raises(Divergence) do
        Effects::Handler.new(keys: KEYS, tools: @tools, replay: recording.call).run(turn: 1, attempt: 1) do
          Rax.perform(effect("tool:notes", "list"))
        end
      end
      assert_includes fewer.message, "3 more effect(s)"
      more = assert_raises(Divergence) do
        Effects::Handler.new(keys: KEYS, tools: @tools, replay: recording.call).run(turn: 1, attempt: 1) do
          task.call
          Rax.perform(effect("tool:notes", "list"))
        end
      end
      assert_includes more.message, "seq 5"
    end

    # Acceptance 4: a denied effect raises Rax::Denied inside the task, which
    # can rescue it; the adapter never runs.
    def test_a_denied_effect_raises_inside_the_task
      value = handler(approver: ->(_e, _m) { :deny }).run(turn: 1, attempt: 1) do
        Rax.perform(effect("tool:notes", "write", "x"))
      rescue Denied => e
        "rescued: #{e.message}"
      end
      assert_equal "rescued: tool:notes.write denied (rule default_outward)", value
      assert_empty @notes_adapter.calls
      assert_equal %w[decision approval_request approval_decision effect_result], types
      assert_equal "denied", @journal.records.last["status"]
      refute(types.include?("effect_intent"))
    end

    def test_without_an_approver_asks_are_denied
      h = Effects::Handler.new(keys: KEYS, tools: @tools, journal: @journal)
      assert_raises(Denied) { h.run(turn: 1, attempt: 1) { Rax.perform(effect("tool:notes", "write", "x")) } }
    end

    def test_a_policy_deny_skips_the_approver
      policy = ->(_e, _c) { [:deny, "no_notes"] }
      approver = ->(*) { flunk "asked" }
      error = assert_raises(Denied) do
        handler(policy: policy, approver: approver).run(turn: 1, attempt: 1) { Rax.perform(effect("tool:notes", "list")) }
      end
      assert_includes error.message, "no_notes"
    end

    def test_invalid_effects_are_errors_without_an_intent
      messages = handler.run(turn: 1, attempt: 1) do
        [effect("tool:mail", "send"), effect("tool:notes", "lst"), effect("tool:notes", "write"),
         effect("tool:notes", "write", Object.new), effect("random", "rand", 0)].map do |e|
          Rax.perform(e)
        rescue EffectError => error
          error.message
        end
      end
      assert_equal "undefined target 'tool:mail'", messages[0]
      assert_equal "undefined method 'lst' for tool:notes", messages[1]
      assert_equal "wrong number of arguments for tool:notes.write (given 0, expected 1)", messages[2]
      assert_includes messages[3], "Object is not a RAX value"
      assert_includes messages[4], "rand takes an Integer"
      refute(types.include?("effect_intent"))
      assert_equal [1], @journal.records.select { |r| r["t"] == "effect_result" }.map { |r| r["seq"] },
                   "only the effect that passed validation got a seq"
    end

    def test_adapter_failures
      results = handler.run(turn: 1, attempt: 1) do
        %w[refuse bad].map do |m|
          Rax.perform(effect("tool:notes", m))
        rescue EffectError => e
          e.message
        end
      end
      assert_equal ["tool:notes.refuse: quota exceeded", "tool:notes.bad returned $: Object is not a RAX value"], results
    end

    def test_an_outward_failure_of_unknown_outcome_needs_attention
      error = assert_raises(NeedsAttention) do
        handler.run(turn: 3, attempt: 1) { Rax.perform(effect("tool:notes", "boom")) }
      end
      assert_includes error.message, "turn 3 seq 1"
      refute_includes error.message, "SECRET"
      assert_equal %w[effect_intent effect_result needs_attention], @journal.durable.last(3)
      assert_equal "unknown", @journal.records.find { |r| r["t"] == "effect_result" }["status"]
      error_ref = @journal.records.find { |r| r["t"] == "effect_result" }["error_ref"]
      refute_includes @journal.blobs.get(error_ref), "SECRET"
    end

    def test_adapters_get_frozen_copies_and_the_task_gets_fresh_values
      seen = nil
      adapter = lambda do |_m, args|
        seen = args
        args
      end
      echo = Effects::Tool.new(target: "tool:echo", specs: { "echo" => Effects::MethodSpec.new(effect_class: :read, arity: 1..1) },
                               adapter: adapter)
      mine = ["text", { k: [1] }]
      back = Effects::Handler.new(keys: KEYS, tools: [echo], journal: @journal).run(turn: 1, attempt: 1) do
        Rax.perform(effect("tool:echo", "echo", mine))
      end
      assert Ractor.shareable?(seen)
      refute seen[0][0].equal?(mine[0])
      assert_equal [mine], back
      refute back.frozen?
      refute back[0][0].frozen?
    end

    def test_perform_outside_the_task_or_from_a_child_fiber_is_refused
      assert_raises(NotInTask) { Rax.perform(effect("clock", "now")) }
      error = handler.run(turn: 1, attempt: 1) do
        Fiber.new { Rax.perform(effect("clock", "now")) }.resume
      rescue NotInTask => e
        e
      end
      assert_kind_of NotInTask, error
      assert_empty @journal.records
    end

    def test_float_and_integer_payloads_are_different_requests
      echo = Effects::Tool.new(target: "tool:echo", specs: { "echo" => Effects::MethodSpec.new(effect_class: :read, arity: 1..1) },
                               adapter: ->(_m, args) { args[0] })
      Effects::Handler.new(keys: KEYS, tools: [echo], journal: @journal).run(turn: 1, attempt: 1) do
        [Rax.perform(effect("tool:echo", "echo", 1)), Rax.perform(effect("tool:echo", "echo", 1.0))]
      end
      macs = @journal.records.select { |r| r["t"] == "effect_result" }.map { |r| r["payload_mac"] }
      refute_equal macs[0], macs[1]
    end
  end
end
