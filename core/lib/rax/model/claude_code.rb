# frozen_string_literal: true

require "json"
require "open3"
require "tmpdir"
require "fileutils"
require "rax/model"

module Rax
  module Model
    # Claude as a language model only (D-0019): one long-lived `claude -p` process with no tools, no MCP servers, no
    # settings and RAX's system prompt, spoken to in stream-json. Claude Code keeps the conversation, so each call
    # sends only the user messages that are new since the last reply. It runs on the person's Claude Code login; no
    # API key is involved.
    class ClaudeCode
      MAX_RESPONSE_BYTES = 1 << 20

      attr_reader :cost_usd

      def initialize(model:, bin: ENV.fetch("CLAUDE_BIN", "claude"), timeout_s: 600, effort: nil)
        @model = model
        @bin = bin
        @timeout_s = timeout_s
        @effort = effort
        @history = nil
        @cost_usd = 0.0
      end

      def name = "claude-code:#{@model}"

      def argv(system)
        a = [@bin, "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
             "--model", @model, "--tools", "", "--system-prompt", system, "--strict-mcp-config",
             "--setting-sources", "", "--no-session-persistence", "--disable-slash-commands",
             "--settings", JSON.generate("autoMemoryEnabled" => false, "disableClaudeAiConnectors" => true)]
        a += ["--effort", @effort] if @effort
        a
      end

      def complete(request)
        start(request.system) unless @stdin
        raise ModelError.new("the system prompt changed in a running conversation", kind: :invalid) if request.system != @system

        new = request.messages.drop(@history.size)
        if request.messages.take(@history.size) != @history || new.empty? || new.any? { _1["role"] != "user" }
          raise ModelError.new("the request does not continue the conversation the process holds", kind: :invalid)
        end

        send_line({ "type" => "user", "message" => { "role" => "user", "content" => new.map { _1["content"] }.join("\n\n") } })
        result = read_result
        text = result["result"].to_s
        @history = request.messages + [{ "role" => "assistant", "content" => text }]
        usage = result["usage"].is_a?(Hash) ? result["usage"] : {}
        read = usage["cache_read_input_tokens"].to_i
        ModelResponse.new(text: text, finish_reason: "stop",
                          usage: { "input" => usage["input_tokens"].to_i + usage["cache_creation_input_tokens"].to_i + read,
                                   "cached_input" => read, "output" => usage["output_tokens"].to_i })
      end

      def close
        @stdin&.close unless @stdin&.closed?
        if @wait && !@wait.join(5)
          Process.kill(:TERM, @wait.pid)
          @wait.join(5) || Process.kill(:KILL, @wait.pid)
        end
        FileUtils.rm_rf(@dir) if @dir
      rescue Errno::ESRCH
        nil
      ensure
        @stdin = @wait = nil
      end

      private

      # An empty working directory, so no project file can reach the model's context.
      def start(system)
        @system = system
        @history = []
        @dir = Dir.mktmpdir("rax-claude-")
        @stdin, @stdout, @stderr, @wait = Open3.popen3(*argv(system), chdir: @dir)
        @err_drain = Thread.new do
          @stderr.read
        rescue IOError
          nil
        end
      rescue SystemCallError => e
        raise ModelError.new("claude could not start: #{e.message}", kind: :invalid)
      end

      def send_line(tree)
        @stdin.write(JSON.generate(tree) + "\n")
        @stdin.flush
      rescue IOError, SystemCallError => e
        raise ModelError.new("claude stopped reading: #{e.message}", kind: :transient)
      end

      def read_result
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @timeout_s
        loop do
          left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          raise ModelError.new("claude did not answer in #{@timeout_s} s", kind: :transient) if left <= 0
          raise ModelError.new("claude did not answer in #{@timeout_s} s", kind: :transient) unless @stdout.wait_readable(left)

          line = @stdout.gets(MAX_RESPONSE_BYTES)
          raise ModelError.new("claude exited: #{@err_drain.value.to_s[0, 300]}", kind: :transient) if line.nil?

          tree = begin
            JSON.parse(line)
          rescue JSON::ParserError
            next
          end
          next unless tree.is_a?(Hash) && tree["type"] == "result"

          @cost_usd = tree["total_cost_usd"].to_f if tree["total_cost_usd"]
          if tree["is_error"]
            raise ModelError.new("claude reported an error: #{tree['result'].to_s[0, 300]}", kind: :transient)
          end

          return tree
        end
      end
    end
  end
end
