# frozen_string_literal: true

require "test_helper"
require "json"
require "stringio"
require "open3"
require "rws/agent/hook"
require "support/guest_helper"

module RWS
  module Agent
    # The SessionStart hook from fixture indexes.
    class HookTest < Minitest::Test
      include GuestHelper

      def setup
        make_dirs
        @home = File.join(@root, "home")
        Dir.mkdir(File.join(@project, ".git"))
      end

      def teardown = remove_dirs

      def hook(input = { "cwd" => @project, "hook_event_name" => "SessionStart" })
        out = StringIO.new
        status = Hook.session_start(stdin: StringIO.new(JSON.generate(input)), stdout: out, env: { "RWS_HOME" => @home })
        return [status, ""] if out.string.empty?

        [status, JSON.parse(out.string).dig("hookSpecificOutput", "additionalContext")]
      end

      def test_the_output_is_session_start_context_as_json
        write_index("turns" => 1, "updated_at" => "x", "values" => [], "methods" => [], "modules" => [], "losses" => [])
        out = StringIO.new
        Hook.session_start(stdin: StringIO.new(JSON.generate("cwd" => @project)), stdout: out, env: { "RWS_HOME" => @home })
        output = JSON.parse(out.string)
        assert_equal ["hookSpecificOutput"], output.keys
        assert_equal "SessionStart", output.dig("hookSpecificOutput", "hookEventName")
        assert_match(/1 turns so far/, output.dig("hookSpecificOutput", "additionalContext"))
      end

      def write_index(index)
        store = Store.new(@home, Store.project_root(@project))
        store.create!
        store.write_index(index)
      end

      def test_no_session_prints_nothing
        assert_equal [0, ""], hook
      end

      def test_rws_knowledge_files_are_named_even_without_a_session
        Dir.mkdir(File.join(@project, ".rws"))
        %w[sales.rb todo.rb].each { File.write(File.join(@project, ".rws", _1), "") }
        File.write(File.join(@project, ".rws", "sales.rb"), "# Monthly sales totals\n")
        File.write(File.join(@project, ".rws", "notes.md"), "")
        assert_equal [0, "This project's .rws already holds Ruby knowledge, loaded into the session `rws` reaches:\n" \
                         "- .rws/sales.rb: Monthly sales totals\n- .rws/todo.rb\n" \
                         "Use it where it fits instead of redoing the work.\n"], hook
        write_index("turns" => 2, "updated_at" => "x", "values" => [], "methods" => [], "modules" => [], "losses" => [])
        assert_match(/\AThis project's .rws already holds.*work\.\nThis project has a persistent Ruby session/m, hook[1])
      end

      def test_the_summary_names_what_the_session_holds
        write_index("turns" => 12, "updated_at" => "2026-12-19T01:02:03Z",
                    "values" => [{ "name" => "todos", "class" => "Hash", "size" => "214 entries" }],
                    "methods" => [{ "name" => "Object#scan", "arity" => 1, "at" => "turn-0003.rb:2" }],
                    "modules" => [{ "name" => "TodoScan", "kind" => "class", "at" => "turn-0004.rb:1" }],
                    "losses" => [{ "name" => "index", "reason" => "TypeError: can't dump hash with default proc" }])
        status, text = hook
        assert_equal 0, status
        assert_equal <<~TEXT, text
          This project has a persistent Ruby session (`rws <<'EOF'`): 12 turns so far, last at 2026-12-19T01:02:03Z.
          values: todos (Hash, 214 entries)
          methods: Object#scan/1 turn-0003.rb:2
          classes and modules: class TodoScan
          not kept across restarts: index
          These are still defined in the session; use them there instead of recomputing them. A call says so when a value it uses is older than the files it was made from.
        TEXT
      end

      def test_the_shapes_of_large_values_are_shown
        write_index("turns" => 1, "updated_at" => "x", "values" => [{ "name" => "rows", "class" => "Array", "size" => "40 items" }],
                    "shapes" => [{ "name" => "rows", "text" => "[{id: Integer 0..39}, ...]" }], "methods" => [], "modules" => [], "losses" => [])
        assert_includes hook[1], "values: rows (Array, 40 items)\n  rows: [{id: Integer 0..39}, ...]\n"
      end

      def test_long_lists_are_cut_and_the_summary_stays_short
        values = (1..300).map { { "name" => "v#{_1}", "class" => "Integer", "size" => nil } }
        write_index("turns" => 300, "updated_at" => "x", "values" => values, "methods" => [], "modules" => [], "losses" => [])
        _, text = hook
        assert_match(/v12 \(Integer\), and 288 more$/, text)
        assert text.lines.size <= Hook::MAX_LINES
        assert text.size < 10_000, "Claude Code caps hook output at 10,000 characters"
      end

      def test_a_subdirectory_finds_the_project_session
        write_index("turns" => 1, "updated_at" => "x", "values" => [], "methods" => [], "modules" => [], "losses" => [])
        sub = File.join(@project, "lib")
        Dir.mkdir(sub)
        assert_match(/1 turns so far/, hook("cwd" => sub)[1])
      end

      def test_a_broken_index_or_input_never_fails_the_session
        store = Store.new(@home, Store.project_root(@project))
        store.create!
        File.write(store.path("index.json"), "{broken")
        assert_equal [0, ""], hook
        out = StringIO.new
        assert_equal 0, Hook.session_start(stdin: StringIO.new("not json"), stdout: out, env: { "RWS_HOME" => @home })
      end

      def test_guest_text_in_the_index_is_sanitized
        write_index("turns" => 1, "updated_at" => "x", "values" => [{ "name" => "a\e[2Jb", "class" => "String", "size" => nil }],
                    "methods" => [], "modules" => [], "losses" => [])
        refute_includes hook[1], "\e"
      end

      def test_the_hook_through_bin_rws
        write_index("turns" => 2, "updated_at" => "x", "values" => [], "methods" => [], "modules" => [], "losses" => [])
        bin = File.expand_path("../../bin/rws", __dir__)
        out, err, status = Open3.capture3({ "RWS_HOME" => @home, "RWS_RUBY" => RbConfig.ruby }, bin, "hook", "session-start",
                                          stdin_data: JSON.generate("cwd" => @project))
        assert status.success?, err
        assert_match(/\AThis project has a persistent Ruby session \(`rws <<'EOF'`\): 2 turns/,
                     JSON.parse(out).dig("hookSpecificOutput", "additionalContext"))
      end

    end
  end
end
