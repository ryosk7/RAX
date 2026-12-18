# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "rax/audit"
require "rax/cli"
require "rax/loop"
require "rax/session"

module Rax
  # core/S10: crashes at every journal write, recovery, resolution and
  # replay verification.
  class RecoveryTest < Minitest::Test
    CLOCK = -> { Time.utc(2026, 12, 18, 1, 2, 3) }

    # A process death: nothing rescues it.
    class SimulatedCrash < Exception; end # rubocop:disable Lint/InheritException

    # Answers by how many answers the conversation already has, so a
    # recovered session continues where it was.
    class StepModel
      STEPS = [
        "```ruby\nn = notes.list.length\n```",
        "```ruby\nnotes.add(\"a\")\n```",
        "```ruby\nx = notes.add(\"b\"); y = clock.now\n```",
        "```ruby\nfinish!(notes.list)\n```",
      ].freeze

      def name
        "step"
      end

      def complete(request)
        index = request.messages.count { |m| m["role"] == "assistant" }
        ModelResponse.new(text: STEPS.fetch(index, "```ruby\nfinish!(:late)\n```"), finish_reason: "stop")
      end
    end

    def setup
      @root = Dir.mktmpdir
      @home = File.join(@root, "home")
      @vault = Vault.new(File.join(@root, "vault"))
      @world = []
      @calls = Hash.new(0)
      @tools = [
        Effects::Tool.new(
          target: "tool:notes",
          specs: { "list" => Effects::MethodSpec.new(effect_class: :read, arity: 0..0),
                   "add" => Effects::MethodSpec.new(effect_class: :outward,
                                                    params: [Effects::Param.new(name: "text", type: :string)]) },
          adapter: lambda do |method, args|
            case method
            when "list" then @world.dup
            when "add"
              @calls[args[0]] += 1
              (@world << args[0]).length
            end
          end,
        ),
        Effects.clock_tool(CLOCK),
      ]
    end

    def teardown
      FileUtils.remove_entry(@root)
    end

    def loop_options(session)
      { journal: session.journal, keys: session.keys, model: StepModel.new, tools: @tools,
        approver: ->(_e, _m) { :allow }, monotonic: -> { 0 }, sleeper: ->(_s) {} }
    end

    # Runs the session to its end, recovering from crashes; returns the
    # final records and the sid.
    def run_session(faults)
      session = Session.create(home: @home, vault: @vault, clock: CLOCK, faults: faults)
      sid = session.sid
      begin
        agent = Loop.new(**loop_options(session))
        agent.start("Add notes a and b.")
        agent.run(max_steps: 10)
      rescue SimulatedCrash
        # Complete lines only: the crash may have torn the last one.
        lines = File.binread(File.join(session.dir, "journal.jsonl")).lines.select { |l| l.end_with?("\n") }
        committed = lines.map { |l| JSON.parse(l) }.select { |r| r["t"] == "turn_commit" }
        session.close
        return recover(sid, committed)
      end
      [session.journal.records, sid, session].tap { session.close }
    end

    def recover(sid, committed_before)
      session = Session.open(home: @home, vault: @vault, sid: sid, clock: CLOCK)
      agent = Loop.recover(**loop_options(session))
      if agent.state == :suspended
        Recovery.unresolved(session.journal.records).each do |attention|
          intent = session.journal.records.find do |r|
            r["t"] == "effect_intent" && r.values_at("turn", "seq") == attention.values_at("turn", "seq")
          end
          text = Value.decode(JSON.parse(session.journal.blobs.get(intent["payload_ref"])))[0]
          outcome = @world.include?(text) ? "executed" : "not_executed"
          Loop.resolve(session.journal, turn: attention["turn"], seq: attention["seq"], outcome: outcome, by: "test")
        end
        agent = Loop.recover(**loop_options(session))
      end
      agent.start("Add notes a and b.") if %i[new opened].include?(agent.state)
      summary = agent.run(max_steps: 10)
      records = session.journal.records
      assert_equal :finished, summary.status, records.map { |r| r["t"] }.join(" ")
      committed_before.each do |commit|
        assert_includes records.map { |r| r["sum"] }, commit["sum"], "a committed turn was lost"
      end
      [records, sid, session]
    ensure
      session&.close
    end

    def clean_run_length
      records, = run_session(nil)
      records.length
    end

    # Acceptance 1 and 2: a crash at every write of every record; recovery
    # never repeats an outward effect, keeps every committed turn and the
    # replay of the result has no divergence.
    def test_a_crash_at_every_write
      length = clean_run_length
      runs = 0
      points = %i[before_write torn after_write fsync after_fsync anchor]
      (0...length).each do |n|
        points.each do |point|
          @world.clear
          @calls.clear
          crashed = false
          faults = lambda do |at, record_n|
            return nil unless record_n == n && !crashed

            return :torn if at == :before_write && point == :torn
            return nil unless at == point || (point == :torn && at == :torn)

            crashed = true
            raise SimulatedCrash
          end
          records, sid, = run_session(faults)
          runs += 1
          @calls.each { |text, count| assert_operator count, :<=, 1, "#{text} added #{count} times (n=#{n} #{point})" }
          session = Session.open(home: @home, vault: @vault, sid: sid, clock: CLOCK)
          report = Audit.replay(session.journal.records, session.journal.blobs, keys: session.keys)
          session.close
          assert_empty report.divergences, "n=#{n} #{point}"
          assert_operator report.turns, :>=, 1
          assert(records.any? { |r| r["t"] == "turn_commit" })
        end
      end
      assert_operator runs, :>, 100
    end

    def test_an_unknown_outward_effect_waits_for_the_person
      crashed = false
      faults = lambda do |at, n|
        # Crash right after the adapter of notes.add("a") ran: the intent is
        # durable and the result is not written yet.
        next nil if crashed || at != :before_write

        session_records = File.read(Dir[File.join(@home, "sessions", "*", "journal.jsonl")].first).lines
        last = JSON.parse(session_records.last) rescue nil
        if last && last["t"] == "effect_intent" && last["class"] == "outward" && n == last["n"] + 1
          crashed = true
          raise SimulatedCrash
        end
      end
      session = Session.create(home: @home, vault: @vault, clock: CLOCK, faults: faults)
      sid = session.sid
      begin
        agent = Loop.new(**loop_options(session))
        agent.start("Add notes a and b.")
        agent.run(max_steps: 10)
        flunk "no crash"
      rescue SimulatedCrash
        session.close
      end
      session = Session.open(home: @home, vault: @vault, sid: sid, clock: CLOCK)
      agent = Loop.recover(**loop_options(session))
      assert_equal :suspended, agent.state
      types = session.journal.records.map { |r| r["t"] }
      assert_equal %w[needs_attention abort suspended], types.last(3)
      session.close

      out = StringIO.new
      env = { "RAX_HOME" => @home, "RAX_VAULT" => File.join(@root, "vault") }
      attention = Recovery.unresolved(Session.open(home: @home, vault: @vault, sid: sid).tap(&:close).journal.records)
      assert_equal 1, attention.length
      code = CLI.main(["resolve", sid, attention[0]["turn"].to_s, attention[0]["seq"].to_s, "executed"], out: out, env: env)
      assert_equal 0, code
      assert_includes out.string, "0 unresolved left"

      session = Session.open(home: @home, vault: @vault, sid: sid, clock: CLOCK)
      agent = Loop.recover(**loop_options(session))
      assert_equal :ready, agent.state
      observation = Conversation.current(session.journal.records, session.journal.blobs).last["content"]
      assert_includes observation, 'status="aborted"'
      assert_includes observation, "notes.add unknown outcome=executed"
      assert_equal :finished, agent.run(max_steps: 5).status
      assert_equal 1, @calls["a"]
      session.close

      out = StringIO.new
      assert_equal 0, CLI.main(["replay", sid], out: out, env: env)
      assert_match(/turn\(s\) replayed, 0 divergence\(s\)/, out.string)
    end

    def test_the_session_lock_is_exclusive
      session = Session.create(home: @home, vault: @vault, clock: CLOCK)
      assert_raises(SessionLocked) { Session.open(home: @home, vault: @vault, sid: session.sid) }
      session.close
      Session.open(home: @home, vault: @vault, sid: session.sid).close
    end

    # Acceptance 3.
    def test_a_rolled_back_journal_is_corrupt
      records, sid, = run_session(nil)
      path = File.join(@home, "sessions", sid, "journal.jsonl")
      lines = File.binread(path).lines
      File.binwrite(path, lines[0...-3].join)
      assert_raises(JournalCorrupt) { Session.open(home: @home, vault: @vault, sid: sid) }
      File.binwrite(path, lines.join.sub('"t":"user_message"', '"t":"user_messagX"'))
      assert_raises(JournalCorrupt) { Session.open(home: @home, vault: @vault, sid: sid) }
      assert_operator records.length, :>, 10
    end

    def test_a_rewritten_tail_with_valid_checksums_is_corrupt
      _, sid, = run_session(nil)
      path = File.join(@home, "sessions", sid, "journal.jsonl")
      lines = File.binread(path).lines
      last = JSON.parse(lines.last)
      last["at"] = "2030-01-01T00:00:00.000Z"
      last["sum"] = Journal.sum(last.except("sum"))
      File.binwrite(path, (lines[0...-1] + [CanonicalJSON.generate(last) + "\n"]).join)
      error = assert_raises(JournalCorrupt) { Session.open(home: @home, vault: @vault, sid: sid) }
      assert_includes error.message, "anchor"
    end

    def test_a_missing_blob_is_corrupt
      _, sid, = run_session(nil)
      blob = Dir[File.join(@home, "sessions", sid, "blobs", "*")].first
      File.delete(blob)
      assert_raises(JournalCorrupt) { Session.open(home: @home, vault: @vault, sid: sid) }
    end

    def test_an_fsync_failure_stops_the_session
      fired = false
      failing = lambda do |at, n|
        next unless at == :fsync && n >= 4 && !fired

        fired = true
        raise Errno::EIO
      end
      session = Session.create(home: @home, vault: @vault, clock: CLOCK, faults: failing)
      agent = Loop.new(**loop_options(session))
      agent.start("task")
      assert_equal :suspended, agent.run(max_steps: 10).status
      assert session.journal.failed?
      assert_raises(JournalFailure) { session.journal.append(:x) }
      sid = session.sid
      session.close
      session = Session.open(home: @home, vault: @vault, sid: sid, clock: CLOCK)
      agent = Loop.recover(**loop_options(session))
      assert_equal :finished, agent.run(max_steps: 10).status
      session.close
    end

    def test_recovery_refuses_other_tools
      _, sid, = run_session(nil)
      session = Session.open(home: @home, vault: @vault, sid: sid, clock: CLOCK)
      options = loop_options(session).merge(tools: [Effects.clock_tool(CLOCK)])
      assert_raises(ArgumentError) { Loop.recover(**options) }
      session.close
    end

    def test_cli_usage_and_errors
      err = StringIO.new
      assert_equal 2, CLI.main(["nope"], err: err, env: { "RAX_HOME" => @home })
      assert_includes err.string, "usage: rax replay SID"
      assert_equal 1, CLI.main(["replay", "0123456789abcdef"], err: err, env: { "RAX_HOME" => @home })
      assert_equal 1, CLI.main(["replay", "../etc"], err: err, env: { "RAX_HOME" => @home })
    end
  end
end
