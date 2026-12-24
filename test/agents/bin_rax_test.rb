# frozen_string_literal: true

require "test_helper"
require "open3"
require "support/guest_helper"
require "rax/client"
require "rax/agent_cli"

module Rax
  # bin/rax, the command agents run, through a real host: `rax ruby` prints the report made for a model
  # (agents/lib/rax/observation.rb). test/core/host_test.rb checks the host itself through the session's own command.
  class BinRaxTest < Minitest::Test
    include GuestHelper

    BIN = File.expand_path("../../bin/rax", __dir__)

    def setup
      make_dirs
      @home = File.join(@root, "home")
      Dir.mkdir(File.join(@project, ".git"))
    end

    def teardown = remove_dirs

    def env = { "RAX_HOME" => @home, "RAX_RUBY" => RbConfig.ruby }

    def rax(*args, stdin: "")
      out, err, status = Open3.capture3(env, BIN, *args, stdin_data: stdin, chdir: @project)
      [out, err, status.exitstatus]
    end

    def test_rax_ruby_reports_each_turn_for_a_model
      out, err, status = rax("ruby", "-e", "def shout(s) = s.upcase + '!'\nx = File.read('a.txt').chomp")
      assert_equal 0, status, err
      assert_match(/\Aturn 1 ok in [\d.]+ ms\n/, out)
      out, = rax("ruby", stdin: "shout(x)")
      assert_match(/^=> "HELLO!" \(String, 6 B\)$/, out)
    end

    def test_an_error_and_a_denied_read_are_in_the_report
      out, _, status = rax("ruby", "-e", "raise 'boom'")
      assert_equal 1, status
      assert_match(/RuntimeError: boom/, out)
      out, = rax("ruby", "-e", "File.read(#{@secret.dump})")
      assert_match(/Errno::/, out)
      refute_match(/rax-test-secret/, out)
    end

    def test_the_session_stays_after_stop
      rax("ruby", "-e", "kept = 41")
      _, err, status = rax("stop")
      assert_equal 0, status, err
      out, err, status = rax("ruby", "-e", "kept + 1")
      assert_equal 0, status, err
      assert_match(/^=> 42 \(Integer\)$/, out)
    end

    def test_a_ruby_without_the_restricted_box_is_told_how_to_get_one
      assert_nil AgentCLI.box_hint
      missing = -> { raise ContainmentUnavailable, "this Ruby has no restricted Ruby::Box" }
      assert_equal AgentCLI::BOX_HINT, AgentCLI.box_hint(check_box: missing)
      assert_match(%r{box/build-ruby}, AgentCLI::BOX_HINT)
    end

    def test_entries_that_start_at_once_report_one_sessions_turns
      replies = Array.new(4) { |i| Thread.new { rax("ruby", "-e", "#{i}") } }.map(&:value)
      assert(replies.all? { _3.zero? }, replies.inspect)
      turns = replies.map { |out, _, _| out[/\Aturn (\d+)/, 1].to_i }.sort
      assert_equal [1, 2, 3, 4], turns
    end
  end
end
