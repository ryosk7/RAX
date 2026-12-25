# frozen_string_literal: true

require "json"
require "rws/store"
require "rws/agent/knowledge"
require "rws/terminal"

module RWS
  module Agent
    # `rws hook session-start`: tells the model in a few lines what the project's Ruby session holds.
    # It reads only the project's index.json and starts no guest. It prints nothing for a project without a
    # session, and never fails the agent's session: errors go to $RWS_HOME/hook.log.
    module Hook
      MAX_LINES = 40
      MAX_ITEMS = 12
      MAX_SHAPES = 6

      module_function

      def session_start(stdin: $stdin, stdout: $stdout, env: ENV)
        home = Store.home(env)
        begin
          input = begin
            JSON.parse(stdin.read.to_s)
          rescue JSON::ParserError
            {}
          end
          dir = input.is_a?(Hash) && input["cwd"].is_a?(String) ? input["cwd"] : (env["CLAUDE_PROJECT_DIR"] || Dir.pwd)
          project = Store.project_root(dir)
          index = Store.new(home, project).read_index
          text = summary(index, Knowledge.note(project))
          stdout.write(JSON.generate(output(text)) + "\n") unless text.empty?
        rescue StandardError => e
          log(home, e)
        end
        0
      end

      # `rws hook after-search`: Claude Code's PostToolUse and PostToolUseFailure hook of its shell and search tools. After a
      # grep it adds the definitions of the names searched for that the model has not seen, and is silent otherwise.
      def after_search(stdin: $stdin, stdout: $stdout, env: ENV)
        home = Store.home(env)
        begin
          input = JSON.parse(stdin.read.to_s)
          given = input["tool_input"].is_a?(Hash) ? input["tool_input"] : {}
          command = input["tool_name"] == "Grep" ? "grep '#{given['pattern'].to_s.delete("'")}'" : given["command"].to_s
          return 0 unless command.include?("grep") || command.match?(/\b(?:rg|ag)\b/)

          require "rws/agent/definitions"
          shown = [JSON.generate(input["tool_response"] || input["error"]), transcript(input["transcript_path"])].join("\n")
          text = Definitions.after(command, Store.project_root(input["cwd"] || Dir.pwd), shown)
          stdout.write(JSON.generate(output(text, input["hook_event_name"] || "PostToolUse")) + "\n") if text
        rescue StandardError => e
          log(home, e, "after-search")
        end
        0
      end

      def transcript(path)
        path.is_a?(String) && File.file?(path) ? File.read(path, encoding: Encoding::UTF_8).scrub : ""
      end

      # Claude Code and Codex both read hook output as JSON whose additionalContext reaches the model; it is printed at
      # startup, on resume and after a compaction of the context.
      def output(text, event = "SessionStart") = { "hookSpecificOutput" => { "hookEventName" => event, "additionalContext" => text } }

      # knowledge: Knowledge.note for the project, or nil.
      def summary(index, knowledge = nil)
        session = index.is_a?(Hash) && index["turns"].is_a?(Integer) && index["turns"].positive?
        return "" unless session || knowledge

        lines = [knowledge].compact
        return lines.join("\n") + "\n" unless session

        lines << "This project has a persistent Ruby session (`rws <<'EOF'`): #{index['turns']} turns so far, " \
                 "last at #{clean(index['updated_at'])}."
        lines << list("values", index["values"]) { |v| "#{v['name']} (#{[v['class'], v['size']].compact.join(', ')})" }
        shapes = Array(index["shapes"]).select { _1.is_a?(Hash) }.first(MAX_SHAPES)
        lines.concat(shapes.map { |s| "  #{clean(s['name'])}: #{clean(s['text'], 450)}" })
        lines << list("methods", index["methods"]) { |m| "#{m['name']}/#{m['arity']}#{m['at'] ? " #{m['at']}" : ''}" }
        lines << list("classes and modules", index["modules"]) { |m| "#{m['kind']} #{m['name']}" }
        lines << list("not kept across restarts", index["losses"]) { |l| l["name"].to_s }
        lines << "These are still defined in the session; use them there instead of recomputing them. A call says so " \
                 "when a value it uses is older than the files it was made from."
        lines.compact.first(MAX_LINES).join("\n") + "\n"
      end

      def list(label, items)
        items = Array(items).select { _1.is_a?(Hash) }
        return nil if items.empty?

        shown = items.first(MAX_ITEMS).map { clean(yield(_1)) }
        more = items.size > MAX_ITEMS ? ", and #{items.size - MAX_ITEMS} more" : ""
        "#{label}: #{shown.join(', ')}#{more}"
      end

      def clean(text, most = 200) = Terminal.sanitize(text.to_s)[0, most]

      def log(home, error, hook = "session-start")
        Dir.mkdir(home, 0o700) unless File.directory?(home)
        File.open(File.join(home, "hook.log"), File::WRONLY | File::APPEND | File::CREAT, 0o600) do |f|
          f.puts("#{Time.now.utc.strftime('%FT%TZ')} #{hook}: #{error.class}: #{error.message}")
        end
      rescue SystemCallError
        nil
      end
    end
  end
end
