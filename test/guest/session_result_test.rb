# frozen_string_literal: true

require "test_helper"
require "json"
require "stringio"
require "support/guest_helper"
require "rws/session"
require "rws/cli"

module RWS
  # What the session returns for a turn: a Result, data only (docs/design/rws-design.md 2.1). How an agent's
  # model reads it is tested in test/agents/session_test.rb.
  class SessionResultTest < Minitest::Test
    include GuestHelper

    def setup
      make_dirs
      @home = File.join(@root, "home")
      @sessions = []
    end

    def teardown
      @sessions.each(&:close)
      remove_dirs
    end

    def open_session(**over)
      s = Session.new(project: @project, home: @home, limits: test_limits(**over))
      @sessions << s
      s
    end

    def reopen(session)
      session.close
      @sessions.delete(session)
      open_session
    end

    def test_a_turn_gives_its_value_output_and_changes
      r = open_session.run("def twice(x) = x * 2\nputs 'hi'\n$stderr.puts 'warn'\nn = twice(21)")
      assert r.ok?
      assert_equal [1, "ok"], [r.turn, r.status]
      assert_equal({ "text" => "42", "class" => "Integer" }, r.value.slice("text", "class"))
      assert_equal ["hi\n", "warn\n"], [r.stdout, r.stderr]
      assert_equal ["Object#twice"], r.changes["defined"].map { _1["name"] }
      assert_equal ["n"], r.changes["assigned"].map { _1["name"] }
      assert_kind_of Numeric, r.ms["ruby"]
      assert_empty r.notes
    end

    def test_an_exception_is_data
      r = open_session.run("x = 1\nnil.upcase")
      assert r.failed?
      assert_equal "error", r.status
      assert_equal "NoMethodError", r.error["class"]
      assert_match(/undefined method 'upcase' for nil/, r.error["message"])
      assert_equal "turn-0001.rb:2", r.error["frames"].first[/\Aturn-0001\.rb:\d+/]
      assert_match(/nil\.upcase\n +\^/, r.error["caret"])
    end

    def test_code_that_does_not_parse_is_not_run
      s = open_session
      r = s.run("def broken(")
      assert_equal ["not_run", 1], [r.status, r.turn]
      assert_match(/\Aturn-0001.rb:1: unexpected end-of-input/, r.message)
      assert_equal [1, "ok"], [s.run("1").turn, s.run("2").status]
    end

    def test_writes_and_a_restore_are_notes
      s = open_session
      r = s.run("File.write('a.txt', 'changed'); kept = [1]")
      assert_equal [:written], r.notes.map(&:kind)
      written = r.notes.first.detail
      assert_equal [{ "path" => "a.txt", "kind" => "changed", "added" => 1, "removed" => 1, "text" => "a.txt (+1 -1)" }], written["files"]
      assert_equal [{ "from" => "hello", "to" => "changed", "places" => 1, "files" => 1,
                      "at" => { "path" => "a.txt", "line" => 1, "removed" => ["hello"], "added" => ["changed"], "more" => 0 } }], written["groups"]
      s = reopen(s)
      r = s.run("kept")
      assert_equal "[1]", r.value["text"]
      assert_equal [:restored], r.notes.map(&:kind)
      assert_equal 1, r.notes.first.detail["turns"]
      assert_equal 1, r.notes.first.detail["values"]
    end

    def test_a_turn_past_a_limit_is_killed
      s = open_session(memory_bytes: 64 * MiB)
      s.run("a = 1")
      r = s.run("x = 'y' * (128 * 1024 * 1024)")
      assert_equal ["killed", "memory", 1], [r.status, r.limit, r.previous]
      assert_equal "1", s.run("a").value["text"]
    end

    def test_a_result_crosses_json_unchanged
      r = open_session.run("File.write('a.txt', 'x'); puts 'out'; 6 * 7")
      assert_equal r, Result.from_json_object(JSON.parse(JSON.generate(r.to_json_object)))
    end

    def test_the_command_prints_what_ruby_would
      ok = Result.new(turn: 1, status: "ok", value: { "text" => "42" }, stdout: "hi\n")
      out, err = capture_io { assert_equal 0, CLI.print_result(ok) }
      assert_equal ["hi\n=> 42\n", ""], [out, err]
      failed = Result.new(turn: 2, status: "error", error: { "class" => "RuntimeError", "message" => "boom",
                                                             "frames" => ["turn-0002.rb:1:in '<main>'"] })
      out, err = capture_io { assert_equal 1, CLI.print_result(failed) }
      assert_equal ["", "RuntimeError: boom\n\tfrom turn-0002.rb:1:in '<main>'\n"], [out, err]
      out, err = capture_io { assert_equal 1, CLI.print_result(Result.new(status: "unavailable", message: "no box")) }
      assert_equal ["", "rws: no box\n"], [out, err]
    end
  end
end
