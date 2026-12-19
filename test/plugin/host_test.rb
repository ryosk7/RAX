# frozen_string_literal: true

require "test_helper"
require "open3"
require "json"
require "support/guest_helper"
require "rax/client"

module Rax
  # One host per project, reached by every entry (D-0026): `rax ruby` from a shell and the MCP server share the
  # same live session.
  class HostTest < Minitest::Test
    include GuestHelper

    BIN = File.expand_path("../../bin/rax", __dir__)
    CLI = File.expand_path("../../core/lib/rax/cli.rb", __dir__)

    def setup
      make_dirs
      @home = File.join(@root, "home")
      Dir.mkdir(File.join(@project, ".git"))
    end

    def teardown = remove_dirs

    def env = { "RAX_HOME" => @home, "RAX_RUBY" => RbConfig.ruby }

    def rax_ruby(*args, stdin: "")
      out, err, status = Open3.capture3(env, BIN, "ruby", *args, stdin_data: stdin, chdir: @project)
      [out, err, status.exitstatus]
    end

    def test_rax_ruby_keeps_the_session_between_calls
      out, err, status = rax_ruby("-e", "def shout(s) = s.upcase + '!'\nx = File.read('a.txt').chomp")
      assert_equal 0, status, err
      assert_match(/\Aturn 1 ok in [\d.]+ ms\n/, out)
      out, = rax_ruby(stdin: "shout(x)")
      assert_match(/^=> "HELLO!" \(String, 6 B\)$/, out)
    end

    def test_an_error_is_printed_and_exits_1
      out, _, status = rax_ruby("-e", "raise 'boom'")
      assert_equal 1, status
      assert_match(/RuntimeError: boom/, out)
    end

    def test_the_box_holds_whichever_entry_the_code_came_through
      out, = rax_ruby("-e", "File.read(#{@secret.dump})")
      assert_match(/Errno::/, out)
      refute_match(/rax-test-secret/, out)
    end

    def test_undo_from_the_shell_reaches_the_same_session
      rax_ruby("-e", "File.write('b.txt', 'new')")
      assert File.exist?(File.join(@project, "b.txt"))
      out, _, status = Open3.capture3(env, BIN, "undo", chdir: @project)
      assert_equal 0, status.exitstatus
      assert_match(/undone/, out)
      refute File.exist?(File.join(@project, "b.txt"))
    end

    def test_the_mcp_server_and_the_shell_share_one_session
      stdin, stdout, _err, wait = Open3.popen3(env.merge("CLAUDE_PROJECT_DIR" => nil), RbConfig.ruby, CLI, "mcp",
                                               chdir: @project)
      stdin.puts(JSON.generate({ "jsonrpc" => "2.0", "id" => 1, "method" => "initialize",
                                 "params" => { "protocolVersion" => "2025-06-18" } }))
      stdin.puts(JSON.generate({ "jsonrpc" => "2.0", "id" => 2, "method" => "tools/call",
                                 "params" => { "name" => "ruby", "arguments" => { "code" => "shared = 7 * 6" } } }))
      stdin.flush
      2.times { stdout.gets }
      out, = rax_ruby("-e", "shared")
      assert_match(/^turn 2 ok .*\n=> 42 \(Integer\)$/, out)
    ensure
      stdin&.close
      wait&.join(10)
    end

    def test_entries_that_start_at_once_find_one_host
      replies = Array.new(4) { |i| Thread.new { rax_ruby("-e", "#{i}") } }.map(&:value)
      assert(replies.all? { _3.zero? }, replies.inspect)
      turns = replies.map { |out, _, _| out[/\Aturn (\d+)/, 1].to_i }.sort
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
