# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "stringio"
require "rax/apply"

module Rax
  # Bringing staged results back into the project (D-0020), on plain directories.
  class ApplyTest < Minitest::Test
    def setup
      @root = File.realpath(Dir.mktmpdir("rax-apply-"))
      @project = File.join(@root, "project")
      @scratch = File.join(@root, "scratch")
      FileUtils.mkdir_p([File.join(@project, "docs"), File.join(@project, ".git"), File.join(@scratch, "out")])
      File.write(File.join(@project, "docs/a.txt"), "old\n")
      File.write(File.join(@project, "keep.txt"), "keep\n")
      File.write(File.join(@project, "gone.txt"), "bye\n")
    end

    def teardown = FileUtils.rm_rf(@root)

    def stage(rel, text)
      path = File.join(@scratch, "out", rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, text)
    end

    def plan = Apply.plan(project: @project, scratch: @scratch)

    def test_adds_changes_and_deletes_are_planned_and_applied_after_approval
      stage("docs/a.txt", "new\n")
      stage("reports/r.csv", "a,b\n1,2\n")
      stage("keep.txt", "keep\n") # unchanged: not a change
      File.write(File.join(@scratch, "out.delete"), "gone.txt\n")
      assert_equal [[:change, "docs/a.txt"], [:add, "reports/r.csv"], [:delete, "gone.txt"]], plan.map { [_1.kind, _1.path] }
      out = StringIO.new
      assert Apply.confirm_and_apply(project: @project, scratch: @scratch, yes: true, output: out)
      assert_equal "new\n", File.read(File.join(@project, "docs/a.txt"))
      assert_equal "a,b\n1,2\n", File.read(File.join(@project, "reports/r.csv"))
      refute File.exist?(File.join(@project, "gone.txt"))
      refute File.exist?(File.join(@scratch, "out")), "what was staged is cleared"
      assert_match(/change  docs\/a.txt \(1 -> 1 lines\)/, out.string)
    end

    def test_nothing_is_written_without_approval
      stage("docs/a.txt", "new\n")
      input = StringIO.new("n\n")
      def input.tty? = true
      refute Apply.confirm_and_apply(project: @project, scratch: @scratch, yes: false, input: input, output: StringIO.new)
      assert_equal "old\n", File.read(File.join(@project, "docs/a.txt"))
      assert File.exist?(File.join(@scratch, "out/docs/a.txt"))
      refute Apply.confirm_and_apply(project: @project, scratch: @scratch, yes: false, input: StringIO.new("y\n"),
                                     output: StringIO.new), "no terminal, no approval"
      assert_equal "old\n", File.read(File.join(@project, "docs/a.txt"))
    end

    def test_a_yes_on_the_terminal_applies
      stage("docs/a.txt", "new\n")
      input = StringIO.new("y\n")
      def input.tty? = true
      assert Apply.confirm_and_apply(project: @project, scratch: @scratch, yes: false, input: input, output: StringIO.new)
      assert_equal "new\n", File.read(File.join(@project, "docs/a.txt"))
    end

    def test_paths_that_leave_the_project_or_touch_git_are_refused
      ["../x", "/etc/x", "a/../../x", ".git/config", "a//b"].each do |rel|
        File.write(File.join(@scratch, "out.delete"), "#{rel}\n")
        assert_raises(Apply::Refused, rel) { plan }
      end
      FileUtils.rm_f(File.join(@scratch, "out.delete"))
      stage(".git/hooks/pre-commit", "x")
      assert_raises(Apply::Refused) { plan }
    end

    def test_links_are_refused_in_scratch_and_in_the_project
      File.symlink("/etc/hostname", File.join(@scratch, "out", "h.txt"))
      assert_raises(Apply::Refused) { plan }
      File.delete(File.join(@scratch, "out", "h.txt"))
      File.symlink(@root, File.join(@project, "up"))
      stage("up/escape.txt", "x")
      assert_raises(Apply::Refused) { plan }
      refute File.exist?(File.join(@root, "escape.txt"))
    end

    def test_deleting_a_missing_file_is_refused_and_nothing_is_applied
      stage("docs/a.txt", "new\n")
      File.write(File.join(@scratch, "out.delete"), "nope.txt\n")
      out = StringIO.new
      refute Apply.confirm_and_apply(project: @project, scratch: @scratch, yes: true, output: out)
      assert_match(/nothing applied: nope.txt/, out.string)
      assert_equal "old\n", File.read(File.join(@project, "docs/a.txt"))
    end

    def test_nothing_staged_is_no_change
      FileUtils.rm_rf(File.join(@scratch, "out"))
      assert_empty plan
      refute Apply.confirm_and_apply(project: @project, scratch: @scratch, yes: true, output: StringIO.new)
    end
  end
end
