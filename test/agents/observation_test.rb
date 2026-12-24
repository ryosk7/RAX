# frozen_string_literal: true

require "test_helper"
require "rws/agent/observation"
require "rws/limits"
require "rws/guest"

module RWS
  module Agent
    # Golden observations (design 7.4, 7.5, 8.4): fixed frames in, exact text out.
    class ObservationTest < Minitest::Test
      LIMITS = Limits.default
      NO_OUTPUT = Guest::Output.new(stdout: "", stderr: "", dropped: 0)

      def reply(**over)
        { "turn" => 12, "status" => "ok", "ms" => { "ruby" => 38.2, "snapshot" => 1.0 },
          "value" => { "text" => '{"lib/a.rb" => 3}', "class" => "Hash", "size" => "1 entry", "truncated" => false },
          "changes" => { "defined" => [], "assigned" => [], "removed" => [] }, "warnings" => [], "losses" => [] }
          .merge(over.transform_keys(&:to_s))
      end

      def turn(r, output: NO_OUTPUT, caret: nil, notes: [], background: nil)
        Observation.turn(reply: r, output: output, caret: caret, limits: LIMITS, notes: notes, background: background)
      end

      def test_a_plain_value
        assert_equal "turn 12 ok in 38 ms\n=> {\"lib/a.rb\" => 3} (Hash, 1 entry)", turn(reply)
      end

      def test_a_truncated_value_says_so
        r = reply(value: { "text" => "[1, 2", "class" => "Array", "size" => "100000 items", "truncated" => true })
        assert_equal "turn 12 ok in 38 ms\n=> [1, 2 (Array, 100000 items, first 2000 chars shown)", turn(r)
      end

      def test_changes_losses_warnings_and_output
        r = reply(
          changes: { "defined" => [{ "name" => "TodoScan.parse", "arity" => 1, "at" => "turn-0012.rb:3" },
                                   { "name" => "TodoScan", "kind" => "class" }],
                     "assigned" => [{ "name" => "todos", "class" => "Hash", "size" => "214 entries" }],
                     "changed" => [{ "name" => "@log", "class" => "Array", "size" => "3 items" }], "removed" => ["old"] },
          losses: [{ "name" => "index", "reason" => "TypeError: can't dump hash with default proc" }],
          warnings: ["turn-0012.rb:7: warning: something\n"],
        )
        out = Guest::Output.new(stdout: "scanned 214 files\n", stderr: "", dropped: 0)
        assert_equal <<~TEXT.chomp, turn(r, output: out)
          turn 12 ok in 38 ms
          => {"lib/a.rb" => 3} (Hash, 1 entry)
          stdout (1 line):
          scanned 214 files
          defined: TodoScan.parse/1 (turn-0012.rb:3), class TodoScan
          assigned: todos (Hash, 214 entries)
          changed: @log (Array, 3 items)
          removed: old
          not kept across restarts: index (TypeError: can't dump hash with default proc)
          warnings:
          turn-0012.rb:7: warning: something
        TEXT
      end

      def test_an_error_with_its_caret_and_suggestion
        r = reply(turn: 13, status: "error", ms: { "ruby" => 2 }, value: nil,
                  error: { "class" => "NoMethodError",
                           "message" => "undefined method 'lenght' for an instance of String (NoMethodError)\nDid you mean?  length",
                           "frames" => ["turn-0013.rb:3:in '<main>'"] })
        caret = "    total = name.lenght\n                ^^^^^^^"
        assert_equal <<~TEXT.chomp, turn(r, caret: caret)
          turn 13 error in 2 ms
          NoMethodError: undefined method 'lenght' for an instance of String
          turn-0013.rb:3
              total = name.lenght
                          ^^^^^^^
          Did you mean?  length
        TEXT
      end

      def test_an_error_in_a_method_of_an_earlier_turn_lists_the_callers
        r = reply(status: "error", value: nil,
                  error: { "class" => "ZeroDivisionError", "message" => "divided by 0 (ZeroDivisionError)",
                           "frames" => ["<internal:x>:1:in 'Integer#/'", "turn-0004.rb:2:in 'Object#ratio'",
                                        "turn-0012.rb:1:in '<main>'"] })
        assert_equal <<~TEXT.chomp, turn(r)
          turn 12 error in 38 ms
          ZeroDivisionError: divided by 0
          turn-0004.rb:2
            from turn-0012.rb:1:in '<main>'
        TEXT
      end

      def test_a_timeout_keeps_its_changes
        r = reply(status: "timeout", value: nil,
                  error: { "class" => "RWS::TurnTimeout", "message" => "the turn passed its soft time budget of 60000 ms",
                           "frames" => ["turn-0012.rb:2:in '<main>'"] },
                  changes: { "defined" => [], "assigned" => [{ "name" => "partial", "class" => "Array", "size" => "3 items" }],
                             "removed" => [] })
        assert_equal <<~TEXT.chomp, turn(r)
          turn 12 timeout in 38 ms
          RWS::TurnTimeout: the turn passed its soft time budget of 60000 ms
          turn-0012.rb:2
          changes made before the timeout are kept
          assigned: partial (Array, 3 items)
        TEXT
      end

      def test_long_output_keeps_its_first_and_last_lines
        text = (1..2000).map { "line #{_1}\n" }.join
        out = Observation.output_section("stdout", text, 200)
        lines = out.lines.map(&:chomp)
        assert_equal "stdout (2000 lines):", lines.first
        assert_equal "line 1", lines[1]
        assert_equal "line 2000", lines.last
        assert_match(/\A\.\.\. \d+ lines, \d+ chars left out \.\.\.\z/, lines.find { _1.start_with?("...") })
        assert out.size < 400
      end

      def test_dropped_output_is_counted
        out = Observation.output_section("stdout", "x\n", 100, dropped: 5000)
        assert_equal "stdout (1 line):\nx\n... 5000 more bytes were not kept", out
      end

      def test_guest_strings_are_shown_as_data
        r = reply(value: { "text" => "\"\e[2J\u202e\"", "class" => "String", "size" => "7 B", "truncated" => false })
        out = Guest::Output.new(stdout: "a\rb\xff\n".b, stderr: "", dropped: 0)
        text = turn(r, output: out)
        refute_match(/[\e\r\u202e]/, text)
        assert_includes text, "\\e[2J\\u{202e}"
        assert_includes text, "a\\rb?"
      end

      def test_background_output_comes_first
        bg = Guest::Output.new(stdout: "late\n", stderr: "", dropped: 0)
        assert_includes turn(reply, background: bg), "turn 12 ok in 38 ms\n=> {\"lib/a.rb\" => 3} (Hash, 1 entry)\nbackground output (1 line):\nlate"
      end

      def test_a_slow_snapshot_is_reported
        assert_match(/saving the session took 250 ms\z/, turn(reply(ms: { "ruby" => 1, "snapshot" => 250 })))
      end

      def test_a_killed_turn
        text = Observation.killed(turn: 14, limit: "memory", output: NO_OUTPUT, limits: LIMITS, previous: 13)
        assert_equal "turn 14 killed: it allocated past the memory limit\nthe turn's changes are lost; the session was restored to the end of turn 13", text
      end

      def test_a_syntax_error
        text = Observation.syntax_error(turn: 5, text: "turn-0005.rb:1: unexpected end-of-input\n    def f(\n          ^")
        assert_equal "turn 5 not run: syntax error\nturn-0005.rb:1: unexpected end-of-input\n    def f(\n          ^", text
      end

      def test_the_restore_line
        text = Observation.restored(turns: 41, methods: 12, modules: 3, values: 9, ms: 412, losses: [{ "name" => "index" }],
                                    failed: [{ "what" => "Report#render", "error" => "NameError: uninitialized constant Foo" }])
        assert_equal "restored session: 41 turns, 12 methods, 3 modules, 9 values (412 ms)\n" \
                     "not restored: index (not kept), Report#render (NameError: uninitialized constant Foo)", text
      end

      def test_malformed_guest_fields_do_not_break_rendering
        r = reply(value: "not a hash", changes: { "defined" => [1, nil, "x"], "assigned" => "no" }, losses: [3], warnings: nil)
        assert_equal "turn 12 ok in 38 ms", turn(r)
      end
    end
  end
end
