# frozen_string_literal: true

require "json"
require "rax/session"
require "rax/client"

module Rax
  # `rax mcp` (design 10.2): the MCP server Claude Code starts over stdio. Newline-delimited JSON-RPC 2.0; the
  # tools ruby, ruby_undo and ruby_reset. The project's code runs in a restricted Ruby::Box of this process
  # (rax-next 4); the wire uses copies of fd 0 and 1, and the box's fd 0, 1 and 2 are not the wire (Guest.stdio). Each request runs in its own thread, so pings are answered during a long turn;
  # the session serializes the turns. Nothing but JSON-RPC is written to stdout.
  class MCP
    PROTOCOL_VERSIONS = %w[2025-11-25 2025-06-18 2025-03-26 2024-11-05].freeze
    MAX_LINE = 64 * 1024 * 1024

    RUBY_TOOL = {
      "name" => "ruby",
      "description" => "Run Ruby code in this project's persistent CRuby 4.0.10 session. Locals, methods, classes " \
                       "and constants stay for later calls and later Claude Code sessions in this project. The " \
                       "working directory is the project: read and edit its files with File, Dir and Prism (.git " \
                       "is read-only); ruby_undo puts a call's writes back. Keep " \
                       "knowledge worth reusing as Ruby in .rax/<topic>.rb (loaded at every session start). " \
                       "No network, no subprocesses, nothing outside the project. json, set, date, time, pp, stringio, strscan " \
                       "and digest are loaded; csv, bigdecimal, base64 and other bundled gems can be required. " \
                       "Returns the value (as inspect, truncated), the output, what the code defined, the files it " \
                       "wrote with line counts, values that will not survive a restart, and errors with their line.",
      "inputSchema" => {
        "type" => "object",
        "properties" => {
          "code" => { "type" => "string", "description" => "Ruby code, run at the top level of the session" },
          "timeout_s" => { "type" => "integer", "minimum" => 1,
                           "description" => "lower the time budget of this call (seconds); it cannot be raised" },
        },
        "required" => ["code"],
        "additionalProperties" => false,
      },
      # Claude Code defers MCP tools behind its tool search; the ruby tool is loaded upfront, so the model sees it
      # without searching for it (D-0022).
      "_meta" => { "anthropic/alwaysLoad" => true },
    }.freeze

    # What Claude Code puts in the model's context for this server, deferred tools or not (D-0022).
    INSTRUCTIONS = "The ruby tool runs Ruby in this project's persistent CRuby session. Prefer it over Bash, Grep " \
                   "and Read when a task reads or aggregates many files, counts, ranks or lists things across them, " \
                   "or takes several steps over the same data: do the work in Ruby and bring back only the result. " \
                   "Values and methods stay for later calls and sessions; reusable knowledge goes in .rax/<topic>.rb; " \
                   "keep 'note' keeps a note through compaction."

    UNDO_TOOL = {
      "name" => "ruby_undo",
      "description" => "Put back the project files that the latest ruby call with writes changed, as they were " \
                       "before it. Each call goes one such ruby call further back.",
      "inputSchema" => { "type" => "object", "properties" => {}, "additionalProperties" => false },
    }.freeze

    RESET_TOOL = {
      "name" => "ruby_reset",
      "description" => "Discard this project's Ruby session and start an empty one. The old session is " \
                       "archived, not deleted; the project's files stay as they are.",
      "inputSchema" => {
        "type" => "object",
        "properties" => { "confirm" => { "type" => "boolean", "const" => true } },
        "required" => ["confirm"],
        "additionalProperties" => false,
      },
    }.freeze

    def initialize(input: $stdin, output: $stdout, log: $stderr, session_factory: nil, project: nil)
      @input = input
      @output = output
      @log = log
      @write = Mutex.new
      @project = project
      @session_factory = session_factory || ->(dir) { Client.new(project: dir) }
      @session = nil
      @session_lock = Mutex.new
      @threads = []
    end

    def run
      @input.binmode
      while (line = @input.gets("\n", MAX_LINE))
        next if line.strip.empty?

        handle_line(line)
      end
    ensure
      @threads.each { _1.join(5) }
      @session&.close
    end

    private

    def handle_line(line)
      message = JSON.parse(line)
    rescue JSON::ParserError
      respond(nil, error: { "code" => -32_700, "message" => "parse error" })
    else
      if message.is_a?(Array)
        replies = message.filter_map { dispatch(_1) }
        write(replies) unless replies.empty?
      else
        @threads << Thread.new(message) { |m| reply = dispatch(m); write(reply) if reply }
        @threads.reject! { !_1.alive? }
      end
    end

    # The reply for one message, or nil for a notification.
    def dispatch(message)
      return invalid(nil) unless message.is_a?(Hash) && message["jsonrpc"] == "2.0" && message["method"].is_a?(String)

      id = message["id"]
      return nil unless message.key?("id") # notifications: initialized, cancelled

      params = message["params"].is_a?(Hash) ? message["params"] : {}
      result =
        case message["method"]
        when "initialize" then initialize_result(params)
        when "ping" then {}
        when "tools/list" then { "tools" => [RUBY_TOOL, UNDO_TOOL, RESET_TOOL] }
        when "tools/call" then call_tool(params)
        else return { "jsonrpc" => "2.0", "id" => id, "error" => { "code" => -32_601, "message" => "method not found" } }
        end
      { "jsonrpc" => "2.0", "id" => id, "result" => result }
    rescue StandardError => e
      @log.puts("rax mcp: #{e.class}: #{e.message}")
      { "jsonrpc" => "2.0", "id" => id, "error" => { "code" => -32_603, "message" => "internal error: #{e.class}" } }
    end

    def invalid(id) = { "jsonrpc" => "2.0", "id" => id, "error" => { "code" => -32_600, "message" => "invalid request" } }

    def initialize_result(params)
      asked = params["protocolVersion"]
      version = PROTOCOL_VERSIONS.include?(asked) ? asked : PROTOCOL_VERSIONS.first
      start_session_in_background
      {
        "protocolVersion" => version,
        "capabilities" => { "tools" => { "listChanged" => false } },
        "serverInfo" => { "name" => "rax", "version" => VERSION },
        "instructions" => INSTRUCTIONS,
      }
    end

    def project_dir
      @project || Store.project_root(ENV["CLAUDE_PROJECT_DIR"].to_s.empty? ? Dir.pwd : ENV["CLAUDE_PROJECT_DIR"])
    end

    def session
      @session_lock.synchronize { @session ||= @session_factory.call(project_dir) }
    end

    # The guest starts and restores while Claude is still reading the tool list (design 8.5).
    def start_session_in_background
      @threads << Thread.new do
        session.warm_up
      rescue StandardError => e
        @log.puts("rax mcp: the session could not start: #{e.class}: #{e.message}")
      end
    end

    def call_tool(params)
      args = params["arguments"].is_a?(Hash) ? params["arguments"] : {}
      reply =
        case params["name"]
        when "ruby"
          code = args["code"]
          return tool_error("the ruby tool needs code (a string)") unless code.is_a?(String)

          timeout = args["timeout_s"]
          session.run(code, timeout_s: timeout.is_a?(Integer) ? timeout : nil)
        when "ruby_undo"
          session.undo
        when "ruby_reset"
          return tool_error("ruby_reset needs confirm: true") unless args["confirm"] == true

          session.reset
        else
          return tool_error("unknown tool #{params['name'].to_s[0, 100]}")
        end
      { "content" => [{ "type" => "text", "text" => reply.text }], "isError" => reply.error }
    rescue ContainmentUnavailable, JournalFailure, JournalCorrupt, ArgumentError, HostUnavailable => e
      tool_error("the ruby tool cannot run: #{e.message}")
    end

    def tool_error(text) = { "content" => [{ "type" => "text", "text" => text }], "isError" => true }

    def respond(id, error:) = write({ "jsonrpc" => "2.0", "id" => id, "error" => error })

    def write(message)
      @write.synchronize do
        @output.write(JSON.generate(message) + "\n")
        @output.flush
      end
    end
  end
end
