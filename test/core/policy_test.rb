# frozen_string_literal: true

require "test_helper"
require "stringio"
require "tmpdir"
require "rax/loop"
require "rax/policy"
require "rax/session"
require "rax/terminal"

module Rax
  # core/S11: policy rules, the terminal approver and its sanitizer.
  class PolicyTest < Minitest::Test
    R = Policy::Rule

    def effect(target, method, *args)
      Effect.new(target: target, method: method, args: args)
    end

    # Acceptance 1: of the matching rules the strongest wins.
    def test_deny_beats_ask_beats_allow
      rules = [
        R.new(name: "notes_ok", target: "tool:notes", verdict: :allow),
        R.new(name: "writes_ask", target: "tool:notes", method: %w[add delete], verdict: :ask),
        R.new(name: "no_secrets", method: "*", matching: ->(args) { args.any? { |a| a.to_s.include?("secret") } },
              verdict: :deny),
        R.new(name: "chat_post", target: "tool:chat", method: "post", verdict: :allow),
      ]
      policy = Policy.new(rules)
      table = [
        [effect("tool:notes", "list"), :read, :allow, "notes_ok"],
        [effect("tool:notes", "add", "x"), :outward, :ask, "writes_ask"],
        [effect("tool:notes", "add", "secret plan"), :outward, :deny, "no_secrets"],
        [effect("tool:notes", "list", "secret"), :read, :deny, "no_secrets"],
        [effect("tool:chat", "post", "hi"), :outward, :allow, "chat_post"],
        [effect("tool:chat", "read"), :read, :allow, "default_read"],
        [effect("tool:chat", "delete"), :outward, :ask, "default_outward"],
        [effect("clock", "now"), :recorded, :allow, "default_recorded"],
      ]
      table.each do |e, effect_class, verdict, rule|
        assert_equal [verdict, rule], policy.call(e, effect_class), "#{e.target}.#{e.method}#{e.args}"
      end
      assert_raises(ArgumentError) { Policy.new([rules[0], rules[0]]) }
      assert_raises(ArgumentError) { R.new(name: "x", verdict: :maybe) }
    end

    PAYLOADS = [
      "\e[2J\e[H", "\e]0;owned\a", "\e]8;;http://x\e\\link\e]8;;\e\\", "a\rb", "\b\b\bok", "\x9b31m", "\u202eevil",
      "zero\u200bwidth", "\xff\xfe".b, "\e[?1049h", "\x07", "\x7f", "line\nnext\ttab",
    ].freeze

    # Acceptance 2: every byte the approver writes is sanitized; the only
    # escape is its own reset.
    def test_the_terminal_sees_no_escape_from_untrusted_text
      PAYLOADS.each do |payload|
        output = StringIO.new
        approver = Terminal::Approver.new(input: StringIO.new("n\n"), output: output)
        target = "tool:x#{payload.dup.force_encoding("UTF-8").scrub}"
        assert_equal :deny, approver.call(effect(target, "m#{payload.dup.force_encoding("UTF-8").scrub}", payload.dup.force_encoding("UTF-8").scrub, { k: payload.dup.force_encoding("UTF-8").scrub }), "mac#{payload.dup.force_encoding("UTF-8").scrub}")
        written = output.string.delete_prefix(Terminal::RESET)
        refute_match(/[\x00-\x08\x0b-\x1f\x7f]/, written, payload.inspect)
        refute_match(/[\u0080-\u009f\u200b-\u200f\u202a-\u202e\u2060-\u2069]/, written, payload.inspect)
        assert output.string.start_with?(Terminal::RESET)
      end
    end

    def test_answers
      [["y\n", :allow], ["YES\n", :allow], ["n\n", :deny], ["\n", :deny], ["", :deny], ["sure\n", [:deny, "sure"]],
       ["n too risky\n", [:deny, "too risky"]], ["y but log it\n", [:allow, "but log it"]]].each do |input, expected|
        approver = Terminal::Approver.new(input: StringIO.new(input), output: StringIO.new)
        assert_equal expected, approver.call(effect("tool:a", "b"), "mac"), input.inspect
      end
    end

    def test_sanitize
      assert_equal "\\e[2J ok\\r \\u{7} \\u{202e}", Terminal.sanitize("\e[2J ok\r \a \u202e")
      assert_equal "a\nb\tc é", Terminal.sanitize("a\nb\tc é")
      assert_equal "?", Terminal.sanitize("\xff".b)
    end

    class SimulatedCrash < Exception; end # rubocop:disable Lint/InheritException

    # Acceptance 3: an approval pending when the process stops does not
    # survive; after recovery the turn is aborted and the model sees it.
    def test_a_pending_approval_at_a_crash_aborts_the_turn
      Dir.mktmpdir do |root|
        home = File.join(root, "home")
        vault = Vault.new(File.join(root, "vault"))
        calls = []
        notes = Effects::Tool.new(target: "tool:notes",
                                  specs: { "add" => Effects::MethodSpec.new(effect_class: :outward, arity: 1..1) },
                                  adapter: ->(_m, args) { calls << args[0] })
        model = Model::Scripted.new(["```ruby\nnotes.add(\"x\")\n```", "```ruby\nfinish!(:done)\n```"])
        session = Session.create(home: home, vault: vault)
        options = { journal: session.journal, keys: session.keys, model: model, tools: [notes],
                    monotonic: -> { 0 }, sleeper: ->(_s) {} }
        agent = Loop.new(**options, approver: ->(_e, _m) { raise SimulatedCrash })
        agent.start("task")
        assert_raises(SimulatedCrash) { agent.run(max_steps: 3) }
        sid = session.sid
        session.close

        session = Session.open(home: home, vault: vault, sid: sid)
        agent = Loop.recover(**options, journal: session.journal, keys: session.keys, approver: ->(_e, _m) { :allow })
        assert_equal :ready, agent.state
        types = session.journal.records.map { |r| r["t"] }
        assert_equal %w[approval_request abort observation recovered], types.last(4)
        observation = Conversation.current(session.journal.records, session.journal.blobs).last["content"]
        assert_includes observation, 'status="aborted"'
        assert_equal :finished, agent.run(max_steps: 3).status
        assert_empty calls
        session.close
      end
    end

    def test_a_comment_is_journaled
      Dir.mktmpdir do |root|
        journal = Journal.open(File.join(root, "s"), sid: "s", keys: SessionKeys.generate, clock: -> { Time.now })
        notes = Effects::Tool.new(target: "tool:notes",
                                  specs: { "add" => Effects::MethodSpec.new(effect_class: :outward, arity: 1..1) },
                                  adapter: ->(_m, _a) { 1 })
        handler = Effects::Handler.new(keys: SessionKeys.generate, tools: [notes], journal: journal,
                                       approver: ->(_e, _m) { [:deny, "not today"] })
        result = handler.run(turn: 1, attempt: 1) do
          Rax.perform(Effect.new(target: "tool:notes", method: "add", args: ["x"]))
        rescue Denied => e
          e.message
        end
        assert_includes result, "denied (rule default_outward)"
        decision = journal.records.find { |r| r["t"] == "approval_decision" }
        assert_equal "not today", journal.blobs.get(decision["comment_ref"])
        journal.close
      end
    end
  end
end
