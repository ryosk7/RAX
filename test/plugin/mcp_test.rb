# frozen_string_literal: true

require "test_helper"
require "open3"
require "json"
require "support/guest_helper"

module Rax
  # A scripted MCP client over stdio against the real server (design 13): `rax mcp` with a temporary
  # $RAX_HOME, started in the project like Claude Code starts it.
  class MCPTest < Minitest::Test
    include GuestHelper

    CLI = File.expand_path("../../core/lib/rax/cli.rb", __dir__)

    def setup
      make_dirs
      @home = File.join(@root, "home")
      Dir.mkdir(File.join(@project, ".git")) # the project's git top level, whatever is above the temp dir
      @in, @out, @err, @wait = Open3.popen3({ "RAX_HOME" => @home, "CLAUDE_PROJECT_DIR" => nil }, RbConfig.ruby, CLI, "mcp",
                                            chdir: @project)
      @id = 0
    end

    def teardown
      @in.close unless @in.closed?
      @wait.join(10) || Process.kill(:KILL, @wait.pid)
      remove_dirs
    end

    def call(method, params = nil)
      @id += 1
      message = { "jsonrpc" => "2.0", "id" => @id, "method" => method }
      message["params"] = params if params
      @in.puts(JSON.generate(message))
      @in.flush
      read_reply(@id)
    end

    def read_reply(id)
      loop do
        line = @out.gets or flunk("the server closed stdout; stderr: #{@err.read}")
        reply = JSON.parse(line)
        return reply if reply["id"] == id
      end
    end

    def handshake
      reply = call("initialize", { "protocolVersion" => "2025-06-18", "capabilities" => {},
                                   "clientInfo" => { "name" => "test", "version" => "0" } })
      @in.puts(JSON.generate({ "jsonrpc" => "2.0", "method" => "notifications/initialized" }))
      reply
    end

    def ruby(code, **extra)
      call("tools/call", { "name" => "ruby", "arguments" => { "code" => code }.merge(extra.transform_keys(&:to_s)) })["result"]
    end

    def test_initialize_negotiates_the_protocol_and_lists_the_tools
      reply = handshake
      assert_equal "2025-06-18", reply.dig("result", "protocolVersion")
      assert_equal "rax", reply.dig("result", "serverInfo", "name")
      assert reply.dig("result", "capabilities", "tools")
      assert_match(/\AThe ruby tool runs Ruby/, reply.dig("result", "instructions"))
      tools = call("tools/list").dig("result", "tools")
      assert_equal({ "anthropic/alwaysLoad" => true }, tools.first["_meta"])
      assert_nil tools.last["_meta"], "ruby_reset stays deferred"
      assert_equal %w[ruby ruby_undo ruby_reset], tools.map { _1["name"] }
      assert_equal ["code"], tools.first.dig("inputSchema", "required")
      assert tools.first["description"].size < 800, "the tool description is paid for in every session"
    end

    def test_an_unknown_protocol_version_gets_the_newest
      require "rax/mcp"
      reply = call("initialize", { "protocolVersion" => "1999-01-01", "capabilities" => {} })
      assert_equal MCP::PROTOCOL_VERSIONS.first, reply.dig("result", "protocolVersion")
    end

    def test_the_ruby_tool_runs_turns_that_persist
      handshake
      first = ruby("words = File.read('a.txt').split\nwords.size")
      assert_equal false, first["isError"], first.dig("content", 0, "text")
      assert_match(/\Aturn 1 ok in [\d.]+ ms\n=> 1 \(Integer\)/, first.dig("content", 0, "text"))
      second = ruby("words.first.upcase")
      assert_match(/=> "HELLO"/, second.dig("content", 0, "text"))
    end

    def test_errors_are_tool_errors_not_protocol_errors
      handshake
      result = ruby("nope_undefined")
      assert_equal true, result["isError"]
      assert_match(/NameError: undefined local variable or method 'nope_undefined'/, result.dig("content", 0, "text"))
      bad = call("tools/call", { "name" => "ruby", "arguments" => {} })["result"]
      assert_equal true, bad["isError"]
      unknown = call("tools/call", { "name" => "python", "arguments" => {} })["result"]
      assert_equal true, unknown["isError"]
    end

    def test_reset_needs_confirmation
      handshake
      ruby("x = 1")
      refused = call("tools/call", { "name" => "ruby_reset", "arguments" => {} })["result"]
      assert_equal true, refused["isError"]
      done = call("tools/call", { "name" => "ruby_reset", "arguments" => { "confirm" => true } })["result"]
      assert_equal false, done["isError"]
      assert_match(/=> nil/, ruby("defined?(x)").dig("content", 0, "text"))
    end

    def test_protocol_errors
      @in.puts("{not json")
      assert_equal(-32_700, JSON.parse(@out.gets).dig("error", "code"))
      assert_equal(-32_601, call("nope/method").dig("error", "code"))
      assert_equal({}, call("ping")["result"])
    end

    def test_pings_are_answered_during_a_long_turn
      handshake
      @id += 1
      long = @id
      @in.puts(JSON.generate({ "jsonrpc" => "2.0", "id" => long, "method" => "tools/call",
                               "params" => { "name" => "ruby", "arguments" => { "code" => "sleep 1.5; :done" } } }))
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_equal({}, call("ping")["result"])
      assert Process.clock_gettime(Process::CLOCK_MONOTONIC) - started < 1.0, "the ping waited for the turn"
      assert_match(/=> :done/, read_reply(long).dig("result", "content", 0, "text"))
    end

    def test_the_session_is_kept_in_the_store_of_the_project
      handshake
      ruby("kept = 42")
      @in.close
      @wait.join(10)
      index = Dir.glob(File.join(@home, "projects", "project-*", "index.json")).first
      assert index, "no index in the store"
      assert_equal ["kept"], JSON.parse(File.read(index))["values"].map { _1["name"] }
    end
  end
end
