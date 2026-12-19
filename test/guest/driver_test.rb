# frozen_string_literal: true

require "test_helper"
require "support/guest_helper"

module Rax
  # The driver and the wire (design 6, 7.1-7.3) with real guests.
  class DriverTest < Minitest::Test
    include GuestHelper

    def setup = make_dirs
    def teardown = remove_dirs

    def test_locals_methods_classes_and_constants_persist_across_turns
      g = start_guest
      run_in_guest("x = 21\ndef twice(n) = n * 2\nclass Box; def self.make = new; end\nLIMIT = 3\n@note = 'n'", guest: g)
      reply = run_in_guest("[twice(x), Box.make.class, LIMIT, @note]", guest: g, turn: 2)
      assert_equal "ok", reply["status"]
      assert_equal '[42, Box, 3, "n"]', value_of(reply)
    end

    def test_the_value_is_kept_as_underscore
      g = start_guest
      run_in_guest("[1, 2, 3]", guest: g)
      assert_equal "6", value_of(run_in_guest("_.sum", guest: g, turn: 2))
    end

    def test_a_failed_turn_keeps_what_it_did_before_the_error
      g = start_guest
      reply = run_in_guest("a = 1\ndef f = 2\nraise 'boom'\nb = 3", guest: g)
      assert_equal "error", reply["status"]
      assert_equal "[1, 2, nil]", value_of(run_in_guest("[a, f, b]", guest: g, turn: 2))
    end

    def test_definitions_and_assignments_are_reported
      reply = run_in_guest(<<~RUBY)
        class Acc
          def add(x) = x
          define_method(:dyn) { 1 }
        end
        module Helpers; def self.h = 1; end
        def top(a, b) = a + b
        items = [1, 2, 3]
        @state = { a: 1 }
        LIMIT = 5
        nil
      RUBY
      defined = reply.dig("changes", "defined").map { _1["name"] }
      assert_includes defined, "Acc"
      assert_includes defined, "Acc#add"
      assert_includes defined, "Acc#dyn"
      assert_includes defined, "Helpers.h"
      assert_includes defined, "Object#top"
      assert_equal "turn-0001.rb:6", reply.dig("changes", "defined").find { _1["name"] == "Object#top" }["at"]
      assigned = reply.dig("changes", "assigned").to_h { [_1["name"], _1] }
      assert_equal "3 items", assigned.dig("items", "size")
      assert_equal "1 entry", assigned.dig("@state", "size")
      assert_equal "Integer", assigned.dig("LIMIT", "class")
    end

    def test_values_written_in_place_are_listed_as_changed
      g = start_guest
      run_in_guest("todos = { a: [1] }; @log = []; LIMIT = [1]; same = [0]", guest: g)
      reply = run_in_guest("todos[:a] << 2; @log << 'x'; LIMIT.push(2); same.dup << 1; nil", guest: g, turn: 2)
      changed = reply.dig("changes", "changed").to_h { [_1["name"], _1] }
      assert_equal %w[@log LIMIT todos], changed.keys.sort
      assert_equal "1 entry", changed.dig("todos", "size")
      assert_equal [], reply.dig("changes", "assigned")
      assert_equal [], run_in_guest("todos = { b: 1 }", guest: g, turn: 3).dig("changes", "changed")
    end

    def test_a_definition_hidden_from_the_hooks_is_found_by_the_diff
      g = start_guest
      run_in_guest("class Module; def method_added(name) = nil; end", guest: g)
      reply = run_in_guest("def hidden = 1", guest: g, turn: 2)
      assert_includes reply.dig("changes", "defined").map { _1["name"] }, "Object#hidden"
    end

    def test_losses_name_values_marshal_refuses
      reply = run_in_guest("counts = Hash.new { |h, k| h[k] = 0 }\nok = [1]\nfn = -> { 1 }\nio = $stdout\n" \
                           "[1].each { |i| @inner = -> { i } }\ndef m = -> { 1 }\n@from_method = m\nnil")
      losses = reply["losses"].to_h { [_1["name"], _1["reason"]] }
      assert_match(/IO/, losses["io"])
      assert_match(/inside a method or block/, losses["@inner"])
      assert_match(/inside a method or block/, losses["@from_method"])
      assert_equal %w[@from_method @inner io], losses.keys.sort # procs over the top level are kept as source
    end

    # A thread a turn started ends with the turn (the box's run), so nothing it would print later reaches another turn.
    def test_output_belongs_to_its_turn_and_threads_end_with_it
      g = start_guest
      run_in_guest("puts 'one'; $stderr.puts 'err'; Thread.new { sleep 0.3; puts 'late' }; nil", guest: g)
      out = g.take_output
      assert_equal "one\n", out.stdout
      assert_equal "err\n", out.stderr
      sleep 0.6
      run_in_guest("puts 'two'", guest: g, turn: 2)
      assert_equal "two\n", g.take_output.stdout
    end

    def test_output_past_the_cap_is_counted_not_kept
      g = start_guest(output_bytes: 1000)
      run_in_guest("print 'x' * 5000; nil", guest: g)
      out = g.take_output
      assert_equal 1000, out.stdout.bytesize
      assert_equal 4000, out.dropped
    end

    def test_the_value_is_rendered_up_to_the_limit
      reply = run_in_guest("(1..100_000).to_a")
      assert reply.dig("value", "truncated")
      assert_equal 2000, value_of(reply).size
      assert_equal "100000 items", reply.dig("value", "size")
    end

    def test_an_inspect_that_raises_is_reported
      reply = run_in_guest("o = Object.new\ndef o.inspect = raise('no')\ndef o.pretty_print(q) = raise('no')\no")
      assert_equal "ok", reply["status"]
      assert_match(/inspect raised RuntimeError/, value_of(reply))
    end

    def test_monkey_patches_do_not_change_the_driver
      g = start_guest
      run_in_guest("module JSON; def self.generate(*) = 'garbage'; end\nclass IO; def syswrite(*) = 0; end\n" \
                   "module Marshal; def self.dump(*) = raise('no'); end\nnil", guest: g)
      reply = run_in_guest("x = 5", guest: g, turn: 2)
      assert_equal "ok", reply["status"]
      assert_empty reply["losses"]
    end

    def test_a_frame_past_the_cap_kills_the_guest
      g = Guest.start(spec, max_frame: 10_000)
      (@guests ||= []) << g
      error = assert_raises(Guest::Killed) { run_in_guest("s = 'x' * 20_000", guest: g) }
      assert_equal "broken_frame", error.limit
    end

    def test_the_guest_cannot_exit_the_process
      g = start_guest
      assert_equal "SecurityError", run_in_guest("exit!(1)", guest: g)["error"]["class"]
      assert_equal "SystemExit", run_in_guest("exit 1", guest: g, turn: 2)["error"]["class"]
      assert_equal "ok", run_in_guest("1", guest: g, turn: 3)["status"]
    end

    def test_the_soft_clock_does_not_leak_into_the_next_turn
      g = start_guest
      reply = run_in_guest("sleep 0.25; 1", guest: g, soft_ms: 300)
      assert_equal "ok", reply["status"]
      sleep 0.2
      reply = run_in_guest("sleep 0.2; 2", guest: g, turn: 2, soft_ms: 5000)
      assert_equal "ok", reply["status"]
      assert_equal "2", value_of(reply)
    end

    def test_errors_carry_frames_and_the_node_id
      reply = run_in_guest("def f(s) = s.lenght\nf('a')")
      error = reply["error"]
      assert_equal "NoMethodError", error["class"]
      assert_match(/Did you mean\?\s+length/, error["message"])
      assert_equal ["turn-0001.rb:1:in 'Object#f'", "turn-0001.rb:2:in '<main>'"], error["frames"]
      assert_kind_of Integer, error["node_id"]
      assert_equal [1, 1], [error["turn"], error["line"]]
    end

    def test_warnings_are_captured
      reply = run_in_guest("warn 'careful'\nWarning.warn(\"deprecated thing\\n\")\n1")
      assert_includes reply["warnings"].join, "deprecated thing"
    end

    def test_bundled_gems_load
      reply = run_in_guest("require 'csv'; require 'bigdecimal'; require 'set'; [CSV.parse_line('a,b'), BigDecimal('1.5').to_s]")
      assert_equal '[["a", "b"], "0.15e1"]', value_of(reply)
    end

    def test_restore_runs_definitions_and_loads_the_snapshot
      g = start_guest
      reply = run_in_guest("Point = Struct.new(:x, :y)\npts = [Point.new(1, 2)]\nfn = -> { 1 }", guest: g)
      snapshot = reply["snapshot"]
      g.kill
      g2 = start_guest
      restored = g2.request({ "t" => "restore", "snapshot" => snapshot,
                              "definitions" => [{ "turn" => 1, "line" => 1, "code" => "Point = Struct.new(:x, :y)" },
                                                { "turn" => 1, "line" => 9, "code" => "raise 'gone'" }] },
                            timeout_ms: 10_000)
      assert_equal "restored", restored["t"]
      assert_equal [{ "turn" => 1, "line" => 9, "error" => "turn-0001.rb:9: RuntimeError: gone" }], restored["failed_definitions"]
      assert_empty restored["dropped"]
      assert_equal "[1, 2]", value_of(run_in_guest("[pts.first.x, pts.first.y]", guest: g2, turn: 2))
      assert_equal "1", value_of(run_in_guest("fn.()", guest: g2, turn: 3))
    end

    def test_a_value_whose_class_is_gone_is_dropped_on_restore
      g = start_guest
      reply = run_in_guest("class Thing; end\nt = Thing.new\nn = 1", guest: g)
      g.kill
      g2 = start_guest
      restored = g2.request({ "t" => "restore", "snapshot" => reply["snapshot"], "definitions" => [] }, timeout_ms: 10_000)
      assert_equal ["t"], restored["dropped"].map { _1["name"] }
      assert_equal "1", value_of(run_in_guest("n", guest: g2, turn: 2))
    end
  end
end
