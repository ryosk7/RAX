# frozen_string_literal: true

require "test_helper"
require "json"
require "stringio"
require "tmpdir"
require "fileutils"
require "rax/hook"
require "rax/work_cli"

module Rax
  # The record of the work from hook events as Claude Code sends them, its index, and `rax work` (rax-memory.md).
  class WorkTest < Minitest::Test
    def setup
      @root = File.realpath(Dir.mktmpdir("rax-work-"))
      @project = File.join(@root, "project")
      @home = File.join(@root, "home")
      FileUtils.mkdir_p(File.join(@project, ".git"))
      File.write(File.join(@project, "a.rb"), "def a = 1\n")
      File.write(File.join(@root, "outside.txt"), "not the project's\n")
      @clock = 0
    end

    def teardown = FileUtils.rm_rf(@root)

    def event(name, session: "s1", **fields)
      { "hook_event_name" => name, "cwd" => @project, "session_id" => session, **fields.transform_keys(&:to_s) }
    end

    def record(input) = Work.record(input, home: @home, clock: -> { Time.at(@clock += 1) })
    def log = Work::Log.new(Store.new(@home, @project))

    def tool(name, input, response, **over) = record(event("PostToolUse", tool_name: name, tool_input: input,
                                                                           tool_response: response, **over))

    def test_prompts_and_tool_calls_become_numbered_steps
      record(event("UserPromptSubmit", prompt: "Rename a to b.\nKeep the tests green."))
      tool("Read", { "file_path" => File.join(@project, "a.rb") }, { "type" => "text", "file" => { "content" => "def a = 1\n" } })
      tool("Bash", { "command" => "ls" }, { "stdout" => "a.rb", "stderr" => "", "interrupted" => false })
      record(event("PostToolUseFailure", tool_name: "Bash", tool_input: { "command" => "false" }, error: "exit 1"))
      steps = log.steps
      assert_equal [1, 2, 3, 4], steps.map { _1["id"] }
      assert_equal %w[prompt tool tool tool], steps.map { _1["kind"] }
      assert_equal "Rename a to b.\nKeep the tests green.", log.text(steps[0], "text")
      assert_equal ["a.rb", "def a = 1\n"], [steps[1]["target"], log.text(steps[1], "out")]
      assert_equal ["ls", "a.rb", false], [steps[2]["target"], log.text(steps[2], "out"), steps[2]["error"]]
      assert_equal ["exit 1", true], [log.text(steps[3], "out"), steps[3]["error"]]
    end

    def test_a_long_output_is_a_blob_and_reads_back_whole
      big = "x" * (Work::INLINE * 3)
      tool("Bash", { "command" => "cat big" }, { "stdout" => big, "stderr" => "" })
      step = log.steps.last
      refute step.key?("out")
      assert_equal big, log.text(step, "out")
    end

    # Only the person's prompts and calls that touched the project reach the guest (rax-memory.md 7).
    def test_only_steps_inside_the_project_go_to_the_guest
      record(event("UserPromptSubmit", prompt: "go"))
      tool("Read", { "file_path" => File.join(@project, "a.rb") }, "def a = 1\n")
      tool("Read", { "file_path" => File.join(@root, "outside.txt") }, "not the project's\n")
      tool("Read", { "file_path" => File.join(@project, "..", "outside.txt") }, "not the project's\n")
      tool("Grep", { "pattern" => "def" }, { "filenames" => ["a.rb"] })
      tool("Bash", { "command" => "cat ../outside.txt" }, { "stdout" => "not the project's\n" })
      File.symlink(File.join(@root, "outside.txt"), File.join(@project, "link.txt"))
      tool("Read", { "file_path" => File.join(@project, "link.txt") }, "not the project's\n")
      assert_equal [1, 2, 5], log.guest_steps(0).map { _1["id"] }
      assert_equal [5], log.guest_steps(2).map { _1["id"] }
      assert_equal "a.rb", log.guest_steps(0)[2]["output"]
    end

    def test_recording_can_be_turned_off_and_on
      assert_equal 0, WorkCLI.main(["off"], dir: @project, home: @home, out: StringIO.new)
      assert_nil record(event("UserPromptSubmit", prompt: "not kept"))
      assert_equal 0, WorkCLI.main(["on"], dir: @project, home: @home, out: StringIO.new)
      refute_nil record(event("UserPromptSubmit", prompt: "kept"))
      assert_equal 1, log.steps.size
    end

    def test_the_index_has_the_prompts_verbatim_the_changed_files_and_the_last_steps
      record(event("UserPromptSubmit", prompt: "Rename a to b."))
      tool("Edit", { "file_path" => File.join(@project, "a.rb"), "old_string" => "a", "new_string" => "b" }, {})
      tool("Bash", { "command" => "rax ruby -e x" }, { "stdout" => "turn 1 ok\nfiles written: lib/c.rb, lib/d.rb" })
      record(event("UserPromptSubmit", prompt: "Now run the tests."))
      text = Work::Index.text(log, session: "s1")
      assert_includes text, "The person asked (verbatim, oldest first):\n[1] Rename a to b.\n[4] Now run the tests.\n"
      assert_includes text, "Files the work changed:\n- a.rb (steps 2)\n- lib/c.rb (steps 3)\n- lib/d.rb (steps 3)\n"
      assert_includes text, "[2] Edit a.rb -> 2 bytes"
      assert_includes text, "rax work show ID"
    end

    # After /clear the new session has no steps yet: the index is the latest work's.
    def test_a_session_with_no_steps_gets_the_latest_work
      record(event("UserPromptSubmit", prompt: "old work", session: "s0"))
      record(event("UserPromptSubmit", prompt: "this work", session: "s1"))
      assert_includes Work::Index.text(log, session: "s2"), "this work"
      refute_includes Work::Index.text(log, session: "s2"), "old work"
      assert_includes Work::Index.text(log, session: "s0"), "old work"
    end

    def test_the_index_stays_under_its_cap
      record(event("UserPromptSubmit", prompt: "first: #{"\u3042" * 3000}"))
      200.times { |i| record(event("UserPromptSubmit", prompt: "prompt #{i} #{'b' * 500}")) }
      400.times { |i| tool("Read", { "file_path" => File.join(@project, "f#{i}.rb") }, "x") }
      text = Work::Index.text(log, session: "s1")
      assert_operator text.bytesize, :<=, Work::Index::CAP_BYTES
      assert_includes text, "[1] first: "
      assert_includes text, "prompt 199"
    end

    def test_session_start_adds_the_index_after_a_compaction_a_clear_or_a_resume_only
      record(event("UserPromptSubmit", prompt: "Rename a to b."))
      %w[compact clear resume startup].each do |source|
        out = StringIO.new
        Hook.session_start(stdin: StringIO.new(JSON.generate(event("SessionStart", source: source))), stdout: out,
                           env: { "RAX_HOME" => @home })
        context = out.string.empty? ? "" : JSON.parse(out.string).dig("hookSpecificOutput", "additionalContext")
        if source == "startup"
          refute_includes context, "Rename a to b."
        else
          assert_includes context, "[1] Rename a to b.", source
        end
      end
    end

    def test_pre_compact_records_and_asks_for_a_short_summary
      out = StringIO.new
      Hook.pre_compact(stdin: StringIO.new(JSON.generate(event("PreCompact", trigger: "auto"))), stdout: out,
                       env: { "RAX_HOME" => @home })
      assert_equal Hook::COMPACT_INSTRUCTIONS, out.string
      assert_equal [%w[compact auto]], log.steps.map { [_1["kind"], _1["trigger"]] }
      record(event("PostCompact", trigger: "auto", compact_summary: "in progress: tests"))
      assert_equal "in progress: tests", log.text(log.steps.last, "text")
    end

    def test_bad_input_never_fails_the_hook
      assert_equal 0, Hook.record(stdin: StringIO.new("not json"), env: { "RAX_HOME" => @home })
      assert_match(/hook: JSON::ParserError/, File.read(File.join(@home, "hook.log")))
      assert_nil record(event("Notification"))
    end

    def test_rax_work_lists_shows_and_finds_steps
      record(event("UserPromptSubmit", prompt: "Find the parser."))
      tool("Grep", { "pattern" => "Parser" }, { "filenames" => ["lib/parser.rb", "lib/other.rb"] })
      out = StringIO.new
      WorkCLI.main([], dir: @project, home: @home, out: out)
      assert_equal "[1] the person's prompt\n[2] Grep Parser -> 26 bytes\n", out.string
      out = StringIO.new
      WorkCLI.main(%w[show 2], dir: @project, home: @home, out: out)
      assert_match(/input: \{"pattern":"Parser"\}\noutput:\nlib\/parser.rb\nlib\/other.rb\n\z/, out.string)
      out = StringIO.new
      WorkCLI.main(["find", "parser\\.rb"], dir: @project, home: @home, out: out)
      assert_equal "[2] Grep Parser -> 26 bytes\n  lib/parser.rb\n", out.string
      assert_equal 1, WorkCLI.main(%w[show 9], dir: @project, home: @home, out: StringIO.new)
    end
  end
end
