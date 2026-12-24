# frozen_string_literal: true

require "json"
require "rws/store"

module RWS
  module Agent
    # `rws hook user-prompt-submit` (D-0028, docs/design/ruby-behind.md 27-31): when the session's
    # context has reached LIMIT tokens, tells the model to do the turn's work in one subagent and finish from its report,
    # so the big history grows by a report instead of by the work. Ruby reads the context from the transcript: the last
    # model call's input, cache write and cache read. Below the limit it prints nothing, and it never fails the agent's
    # session: errors go to $RWS_HOME/hook.log. Installed only by `rws setup claude --handoff`.
    module Handoff
      LIMIT = 100_000
      TEXT = "This session's context is %<k>dk tokens, so every step you take here reads all of it again. Do this " \
             "turn's work in one subagent (the Agent tool, general-purpose): brief it with what it needs from this " \
             "conversation, and finish from what it reports back."

      module_function

      def user_prompt_submit(stdin: $stdin, stdout: $stdout, env: ENV)
        input = begin
          JSON.parse(stdin.read.to_s)
        rescue JSON::ParserError
          {}
        end
        path = input.is_a?(Hash) ? input["transcript_path"] : nil
        tokens = path.is_a?(String) && File.file?(path) ? context(path) : 0
        text = advice(tokens, limit(env))
        stdout.write(JSON.generate(output(text)) + "\n") if text
        0
      rescue StandardError => e
        log(env, e)
        0
      end

      def limit(env)
        Integer(env.fetch("RWS_HANDOFF_LIMIT", LIMIT.to_s))
      rescue ArgumentError
        LIMIT
      end

      def advice(tokens, limit) = tokens >= limit ? format(TEXT, k: tokens / 1000) : nil

      def output(text) = { "hookSpecificOutput" => { "hookEventName" => "UserPromptSubmit", "additionalContext" => text } }

      # The context of the transcript's last model call; 0 if it has none.
      def context(path)
        last = nil
        File.foreach(path) do |line|
          next unless line.include?("\"usage\"")

          usage = begin
            JSON.parse(line).dig("message", "usage")
          rescue JSON::ParserError, TypeError
            nil
          end
          last = usage if usage.is_a?(Hash)
        end
        return 0 unless last

        %w[input_tokens cache_creation_input_tokens cache_read_input_tokens].sum { last[_1].to_i }
      end

      def log(env, error)
        home = Store.home(env)
        Dir.mkdir(home, 0o700) unless File.directory?(home)
        File.open(File.join(home, "hook.log"), File::WRONLY | File::APPEND | File::CREAT, 0o600) do |f|
          f.puts("#{Time.now.utc.strftime('%FT%TZ')} user-prompt-submit: #{error.class}: #{error.message}")
        end
      rescue SystemCallError
        nil
      end
    end
  end
end
