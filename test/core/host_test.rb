# frozen_string_literal: true

require "test_helper"
require "open3"
require "json"
require "support/guest_helper"
require "rws/client"

module RWS
  # One host per project, reached by every entry: `rws` with code from a shell, undo and reset share the
  # same live session.
  class HostTest < Minitest::Test
    include GuestHelper

    EXE = File.expand_path("../../core/exe/rws", __dir__)
    CLI = File.expand_path("../../core/lib/rws/cli.rb", __dir__)

    def setup
      make_dirs
      @home = File.join(@root, "home")
      Dir.mkdir(File.join(@project, ".git"))
    end

    def teardown = remove_dirs

    # As from a shell: the command turns Ruby::Box on itself.
    def env = { "RWS_HOME" => @home, "RUBY_BOX" => nil }

    def rws_ruby(code, *args)
      out, err, status = Open3.capture3(env, RbConfig.ruby, EXE, *args, stdin_data: code, chdir: @project)
      [out, err, status.exitstatus]
    end

    def test_rws_keeps_the_session_between_calls
      out, err, status = rws_ruby("def shout(s) = s.upcase + '!'\nx = File.read('a.txt').chomp")
      assert_equal 0, status, err
      assert_equal "=> \"hello\"\n", out
      out, = rws_ruby("shout(x)")
      assert_equal "=> \"HELLO!\"\n", out
    end

    def test_the_ways_to_pass_code_and_the_usage_for_anything_else
      out, err, status = rws_ruby("sleep 5", "--timeout", "1")
      assert_equal [1, ""], [status, out], err
      assert_equal ["=> 2\n", "", 0], rws_ruby("", "-e", "1 + 1")
      assert_equal ["=> 3\n", "", 0], rws_ruby("", "--timeout", "5", "-e", "1 + 2")
      [["1", "ruby"], ["1", "ruby", "-e", "1"], ["1", "-e"], ["", "-e", ""], ["1", "--timeout"], ["1", "--timeout", "x"], [""]].each do |args|
        out, err, status = rws_ruby(*args)
        assert_equal [2, ""], [status, out], args.inspect
        assert_match(/\Ausage: rws /, err)
      end
    end

    def test_an_error_is_printed_and_exits_1
      out, err, status = rws_ruby("raise 'boom'")
      assert_equal 1, status
      assert_equal "", out
      assert_match(/\ARuntimeError: boom\b/, err)
    end

    def test_the_box_holds_whichever_entry_the_code_came_through
      out, err, status = rws_ruby("File.read(#{@secret.dump})")
      assert_equal 1, status
      assert_match(/\AErrno::/, err)
      refute_match(/rws-test-secret/, out + err)
    end

    def test_undo_from_the_shell_reaches_the_same_session
      rws_ruby("File.write('b.txt', 'new')")
      assert File.exist?(File.join(@project, "b.txt"))
      out, _, status = Open3.capture3(env, RbConfig.ruby, EXE, "undo", chdir: @project)
      assert_equal 0, status.exitstatus
      assert_match(/undone/, out)
      refute File.exist?(File.join(@project, "b.txt"))
    end

    # After a change to rws's own code, `rws stop` ends the host, so the next call starts one with the new code; the
    # session's image keeps what it held.
    def test_stop_ends_the_host_and_the_session_stays
      rws_ruby("kept = 41")
      out, err, status = Open3.capture3(env, RbConfig.ruby, EXE, "stop", chdir: @project)
      assert status.success?, err
      assert_equal "stopped the host of #{@project}\n", out
      refute File.exist?(Host.socket_path(@home, @project))
      out, = Open3.capture3(env, RbConfig.ruby, EXE, "stop", chdir: @project)
      assert_equal "no host was running for #{@project}\n", out
      out, err, status = rws_ruby("kept + 1")
      assert_equal 0, status, err
      assert_equal "=> 42\n", out
    end

    def test_entries_that_start_at_once_find_one_host
      # Each turn counts in the one session's global, so one host ran all four, one at a time.
      replies = Array.new(4) { Thread.new { rws_ruby("$turns = ($turns || 0) + 1") } }.map(&:value)
      assert(replies.all? { _3.zero? }, replies.inspect)
      turns = replies.map { |out, _, _| out[/\A=> (\d+)$/, 1].to_i }.sort
      assert_equal [1, 2, 3, 4], turns
    end

    def test_the_socket_directory_belongs_to_the_user_alone
      dir = Host.socket_dir
      st = File.lstat(dir)
      assert st.directory?
      assert_equal Process.uid, st.uid
      assert_equal 0, st.mode & 0o077
      assert_operator Host.socket_path(@home, @project).bytesize, :<, 104
    end
  end
end
