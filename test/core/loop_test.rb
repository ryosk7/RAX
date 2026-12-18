# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "rax/audit"
require "rax/loop"
require "rax/journal"

module Rax
  # core/S8 acceptance 1 and 2: a scripted session, its journal, and the
  # conversation rebuilt from it.
  class LoopTest < Minitest::Test
    KEYS = SessionKeys.generate
    CLOCK = -> { Time.utc(2026, 12, 18, 1, 2, 3) }

    def setup
      @dir = Dir.mktmpdir
      @journal = Journal.open(@dir, sid: "s1", keys: KEYS, clock: CLOCK)
      notes = []
      @notes = Effects::Tool.new(
        target: "tool:notes",
        specs: {
          "list" => Effects::MethodSpec.new(effect_class: :read, arity: 0..0, doc: "all notes"),
          "add" => Effects::MethodSpec.new(effect_class: :outward, params: [Effects::Param.new(name: "text", type: :string)]),
        },
        adapter: lambda do |method, args|
          case method
          when "list" then notes.dup
          when "add" then (notes << args[0]).length
          end
        end,
      )
    end

    # Every session a test makes replays without a divergence (S10
    # acceptance 2).
    def teardown
      records = @journal.records
      if records.any? { |r| r["t"] == "session_open" }
        report = Audit.replay(records, @journal.blobs, keys: KEYS)
        assert_empty report.divergences, report.divergences.inspect
      end
      @journal.close
      FileUtils.remove_entry(@dir)
    end

    def loop_with(responses, approver: ->(_e, _m) { :allow }, **options)
      @model = Model::Scripted.new(responses)
      Loop.new(journal: @journal, keys: KEYS, model: @model, tools: [@notes, Effects.clock_tool(CLOCK)],
               approver: approver, monotonic: -> { 0 }, sleeper: ->(_s) {}, **options)
    end

    def fence(code)
      "```ruby\n#{code}\n```"
    end

    def types
      @journal.records.map { |r| r["t"] }
    end

    def test_a_scripted_session_runs_to_finish
      agent = loop_with([
        "Let me look.\n#{fence('n = notes.list.length')}",
        fence('notes.add("buy milk"); x = [1, 2'),
        fence('notes.add("buy milk")'),
        fence("finish!(\"added; #{'#{notes.list.length}'} notes\")"),
      ])
      agent.start("Add a note to buy milk.")
      summary = agent.run(max_steps: 10)
      assert_equal :finished, summary.status
      assert_equal "added; 1 notes", summary.answer
      assert_equal [4, 4], [summary.turns, summary.model_calls]
      assert_equal %w[session_open user_message
                      model_request model_response turn_begin decision effect_intent effect_result turn_end turn_commit
                      observation
                      model_request model_response turn_begin turn_end abort observation
                      model_request model_response turn_begin decision approval_request approval_decision
                      effect_intent effect_result turn_end turn_commit observation
                      model_request model_response turn_begin decision effect_intent effect_result turn_end turn_commit
                      observation], types
      commits = @journal.records.select { |r| r["t"] == "turn_commit" }.map { |r| r["turn"] }
      assert_equal [1, 3, 4], commits
      snapshot = @journal.blobs.get(@journal.records.reverse.find { |r| r["t"] == "turn_commit" }["snapshot_ref"])
      assert_equal({ "n" => 0 }, Script::Snapshot.decode(snapshot.force_encoding("UTF-8"), limits: Script::Limits.new).locals)
    end

    def test_observations_reach_the_model
      agent = loop_with([fence("notes.list"), fence("nope"), fence("finish!(1)")])
      agent.start("task")
      agent.run(max_steps: 5)
      second = @model.requests[1].messages.last["content"]
      assert_match(/\A<turn n="1" status="ok" steps="\d+" effects="1" k="[\w-]{8}">\n<value>\[\]<\/value>/, second)
      assert_includes second, "1 notes.list ok"
      third = @model.requests[2].messages.last["content"]
      assert_includes third, "undefined local variable or method 'nope' for main (NameError)"
      assert_includes @model.requests[0].system, "notes.add(text (String)) -> outward"
      assert_includes @model.requests[0].system, "notes.list(0..0 arguments) -> read  # all notes"
    end

    # Acceptance 2: every request the model got is rebuilt byte for byte
    # from the journal.
    def test_the_conversation_is_rebuilt_from_the_journal
      agent = loop_with([
        "No code, a question.", fence('notes.add("a"); p 1'), "two blocks\n#{fence('1')}\n#{fence('2')}",
        ModelError.new("busy", kind: :overloaded), fence("finish!(:ok)"),
      ])
      agent.start("first")
      assert_equal :waiting_user, agent.step
      agent.reply("go on")
      assert_equal :finished, agent.run(max_steps: 10).status
      records = @journal.records
      rebuilt = Conversation.messages(records, @journal.blobs)
      system = Conversation.system_text([@notes, Effects.clock_tool(CLOCK)])
      sent = @model.requests.uniq(&:canonical)
      assert_equal sent.length, rebuilt.length
      rebuilt.zip(sent).each do |messages, request|
        again = ModelRequest.new(system: system, messages: messages, max_output_tokens: 2048, stop: [], options: {})
        assert_equal request.canonical, again.canonical
      end
      refs = records.select { |r| r["t"] == "model_request" }.map { |r| r["request_ref"] }
      assert_equal @model.requests.map(&:canonical), refs.map { |ref| @journal.blobs.get(ref).force_encoding("UTF-8") }
      assert_includes rebuilt[3].last["content"], "(only the first ruby block ran; 1 more was ignored)"
      attempts = records.select { |r| r["t"] == "model_request" }.map { |r| r["attempt"] }
      assert_equal [1, 1, 1, 1, 2], attempts
      assert_equal ["overloaded"], records.select { |r| r["t"] == "model_error" }.map { |r| r["kind"] }
    end

    def test_an_invalid_model_error_suspends
      agent = loop_with([ModelError.new("bad request", kind: :invalid)])
      agent.start("task")
      assert_equal :suspended, agent.run(max_steps: 3).status
      assert_equal %w[model_request model_error suspended], types.last(3)
    end

    def test_repeated_transient_errors_suspend_after_three_attempts
      agent = loop_with(Array.new(3) { ModelError.new("down", kind: :transient) })
      agent.start("task")
      assert_equal :suspended, agent.run(max_steps: 3).status
      assert_equal 3, types.count("model_request")
    end

    def test_a_denied_effect_is_observed
      agent = loop_with([fence('begin; notes.add("x"); rescue Rax::Denied => e; e.message; end'), fence("finish!(0)")],
                        approver: Effects::DENY_ALL)
      agent.start("task")
      agent.run(max_steps: 5)
      observation = @model.requests[1].messages.last["content"]
      assert_includes observation, "1 notes.add denied rule="
      assert_includes observation, "denied (rule"
    end

    def test_an_unknown_outward_outcome_suspends
      boom = Effects::Tool.new(target: "tool:boom", specs: { "go" => Effects::MethodSpec.new(effect_class: :outward, arity: 0..0) },
                               adapter: ->(_m, _a) { raise IOError, "lost" })
      model = Model::Scripted.new([fence("boom.go")])
      agent = Loop.new(journal: @journal, keys: KEYS, model: model, tools: [boom], approver: ->(_e, _m) { :allow },
                       monotonic: -> { 0 }, sleeper: ->(_s) {})
      agent.start("task")
      assert_equal :suspended, agent.run(max_steps: 3).status
      assert_equal %w[effect_result needs_attention abort suspended], types.last(4)
    end

    def test_state_carries_across_turns_and_failures_restore_it
      agent = loop_with([fence("a = [1]; def f(x) = x * 2"), fence("a << 2; raise \"no\""), fence("finish!([a, f(a.length)])")])
      agent.start("task")
      assert_equal [[1], 2], agent.run(max_steps: 5).answer
    end
  end
end
