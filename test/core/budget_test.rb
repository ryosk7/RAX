# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "rax/audit"
require "rax/loop"
require "rax/session"

module Rax
  # core/S12: session budgets stop sessions deterministically (design 10).
  class BudgetTest < Minitest::Test
    CLOCK = -> { Time.utc(2026, 12, 18, 1, 2, 3) }

    def setup
      @root = Dir.mktmpdir
      @home = File.join(@root, "home")
      @vault = Vault.new(File.join(@root, "vault"))
      @slow = Effects::Tool.new(target: "tool:slow",
                                specs: { "wait" => Effects::MethodSpec.new(effect_class: :read, arity: 1..1) },
                                adapter: ->(_m, args) { sleep(args[0] / 1000.0) || args[0] })
    end

    def teardown
      FileUtils.remove_entry(@root)
    end

    def response(text, input: 100, output: 10)
      ModelResponse.new(text: text, finish_reason: "stop", usage: { "input" => input, "cached_input" => 0, "output" => output })
    end

    def responses
      Array.new(10) { |i| response("```ruby\nx = #{i}\n```", input: 100 * (i + 1), output: 7) }
    end

    # Runs a fresh session and returns its record types and summary.
    def run_session(budget, script = responses, limits: Script::Limits.new)
      session = Session.create(home: @home, vault: @vault, clock: CLOCK)
      agent = Loop.new(journal: session.journal, keys: session.keys, model: Model::Scripted.new(script), tools: [@slow],
                       limits: limits, budget: budget, approver: ->(_e, _m) { :allow }, monotonic: -> { 0 },
                       sleeper: ->(_s) {})
      agent.start("task")
      summary = agent.run(max_steps: 20)
      records = session.journal.records
      report = Audit.replay(records, session.journal.blobs, keys: session.keys)
      assert_empty report.divergences
      [records, summary, session]
    ensure
      session&.close
    end

    def suspended_reason(records)
      records.reverse.find { |r| r["t"] == "suspended" }&.fetch("reason")
    end

    def test_budgets_stop_sessions_at_the_same_place_every_time
      {
        Loop::Budget.new(max_turns: 3) => ["budget: turns 3 of 3", 3],
        Loop::Budget.new(max_model_calls: 4) => ["budget: model calls 4 of 4", 4],
        Loop::Budget.new(max_input_tokens: 1000) => ["budget: input tokens 1000 of 1000", 4],
        Loop::Budget.new(max_output_tokens: 20) => ["budget: output tokens 21 of 20", 3],
      }.each do |budget, (reason, calls)|
        first, summary, = run_session(budget)
        second, = run_session(budget)
        assert_equal :suspended, summary.status
        assert_equal reason, suspended_reason(first)
        assert_equal calls, summary.model_calls, reason
        assert_equal first.map { |r| r["t"] }, second.map { |r| r["t"] }
      end
    end

    def test_a_larger_budget_continues_the_session
      records, _, session = run_session(Loop::Budget.new(max_turns: 2))
      assert_equal "budget: turns 2 of 2", suspended_reason(records)
      session = Session.open(home: @home, vault: @vault, sid: session.sid, clock: CLOCK)
      agent = Loop.recover(journal: session.journal, keys: session.keys, model: Model::Scripted.new(responses.drop(2)),
                           tools: [@slow], budget: Loop::Budget.new(max_turns: 4), monotonic: -> { 0 }, sleeper: ->(_s) {})
      summary = agent.run(max_steps: 10)
      assert_equal [:suspended, 4], [summary.status, summary.turns]
      assert_equal "budget: turns 4 of 4", suspended_reason(session.journal.records)
      session.close
    end

    def test_model_attempts_are_configurable
      session = Session.create(home: @home, vault: @vault, clock: CLOCK)
      errors = Array.new(5) { ModelError.new("busy", kind: :overloaded) }
      agent = Loop.new(journal: session.journal, keys: session.keys, model: Model::Scripted.new(errors + responses),
                       max_model_attempts: 5, monotonic: -> { 0 }, sleeper: ->(_s) {})
      agent.start("task")
      assert_equal :suspended, agent.run(max_steps: 1).status
      assert_equal 5, session.journal.records.count { |r| r["t"] == "model_request" }
      session.close
    end

    # Time spent in effects does not count as the turn's wall time; it has
    # its own cap. Replay checks such a turn's effects, not its timing.
    def test_wall_time_excludes_effects_and_effect_time_has_a_cap
      fast_wall = Script::Limits.new(max_wall_ms: 50)
      records, = run_session(Loop::Budget.new, [response("```ruby\nslow.wait(120); slow.wait(1)\n```"), response("```ruby\nfinish!(1)\n```")],
                     limits: fast_wall)
      assert_equal "ok", records.find { |r| r["t"] == "turn_end" }["status"]

      # Margins wide enough for a loaded machine: the effect time includes the
      # journal's fsyncs, so one 600 ms effect stays under the 1000 ms cap and
      # two never do.
      capped = Script::Limits.new(max_effect_ms: 1000)
      records, _, session = run_session(Loop::Budget.new, [response("```ruby\nslow.wait(600); slow.wait(600); slow.wait(1)\n```"),
                                                   response("```ruby\nfinish!(1)\n```")], limits: capped)
      ended = records.find { |r| r["t"] == "turn_end" }
      assert_equal "budget", ended["status"]
      session = Session.open(home: @home, vault: @vault, sid: session.sid, clock: CLOCK)
      assert_includes session.journal.blobs.get(ended["error_ref"]), "effect time of 1000 ms exceeded"
      assert_equal 2, records.count { |r| r["t"] == "effect_result" }
      session.close

      looping = Script::Limits.new(max_wall_ms: 30, max_steps: 100_000_000)
      records, = run_session(Loop::Budget.new, [response("```ruby\nwhile true; end\n```"), response("```ruby\nfinish!(1)\n```")],
                     limits: looping)
      ended = records.find { |r| r["t"] == "turn_end" }
      assert_equal "budget", ended["status"]
    end
  end
end
