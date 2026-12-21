# frozen_string_literal: true

require "json"
require "rax/store"
require "rax/knowledge"
require "rax/terminal"

module Rax
  # `rax hook session-start` (design 10.1): tells the model in a few lines what the project's Ruby session holds.
  # It reads only the project's index.json and starts no guest. It prints nothing for a project without a
  # session, and never fails the agent's session: errors go to $RAX_HOME/hook.log.
  module Hook
    MAX_LINES = 40
    MAX_ITEMS = 12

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

    # Claude Code and Codex both read hook output as JSON whose additionalContext reaches the model; it is printed at
    # startup, on resume and after a compaction of the context.
    # `rax hook post-tool` (Claude Code's PostToolUse and PostToolUseFailure on Bash; a failed test run exits non-zero): when the agent's test run failed, the traced rerun of
    # the failing tests (Rerun) goes next to the result. Prints nothing otherwise; never fails the agent's session.
    def post_tool(stdin: $stdin, stdout: $stdout, env: ENV)
      require "rax/rerun"
      input = JSON.parse(stdin.read.to_s)
      text = input.is_a?(Hash) ? Rerun.context_for(input, env: env) : nil
      stdout.write(JSON.generate({ "hookSpecificOutput" => { "hookEventName" => input["hook_event_name"] || "PostToolUse", "additionalContext" => text } }) + "\n") if text
      0
    rescue StandardError => e
      log(Store.home(env), e, "post-tool")
      0
    end
    
    def output(text) = { "hookSpecificOutput" => { "hookEventName" => "SessionStart", "additionalContext" => text } }

    # knowledge: Knowledge.note for the project, or nil.
    def summary(index, knowledge = nil)
      session = index.is_a?(Hash) && index["turns"].is_a?(Integer) && index["turns"].positive?
      return "" unless session || knowledge

      lines = [knowledge].compact
      return lines.join("\n") + "\n" unless session

      lines << "This project has a persistent Ruby session (`rax ruby`): #{index['turns']} turns so far, " \
               "last at #{clean(index['updated_at'])}."
      lines << list("values", index["values"]) { |v| "#{v['name']} (#{[v['class'], v['size']].compact.join(', ')})" }
      lines << list("methods", index["methods"]) { |m| "#{m['name']}/#{m['arity']}#{m['at'] ? " #{m['at']}" : ''}" }
      lines << list("classes and modules", index["modules"]) { |m| "#{m['kind']} #{m['name']}" }
      lines << list("not kept across restarts", index["losses"]) { |l| l["name"].to_s }
      kept = Array(index["kept"]).grep(String).first(MAX_ITEMS)
      lines << "Notes kept with `keep`:" unless kept.empty?
      kept.each { lines << "- #{clean(_1)}" }
      lines << "These are still defined in the session; use them from `rax ruby` instead of recomputing them."
      lines.compact.first(MAX_LINES).join("\n") + "\n"
    end

    def list(label, items)
      items = Array(items).select { _1.is_a?(Hash) }
      return nil if items.empty?

      shown = items.first(MAX_ITEMS).map { clean(yield(_1)) }
      more = items.size > MAX_ITEMS ? ", and #{items.size - MAX_ITEMS} more" : ""
      "#{label}: #{shown.join(', ')}#{more}"
    end

    def clean(text) = Terminal.sanitize(text.to_s)[0, 200]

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
