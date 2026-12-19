# frozen_string_literal: true

require "json"
require "rax/store"
require "rax/terminal"

module Rax
  # `rax hook session-start` (design 10.3): tells Claude in a few lines what the project's Ruby session holds.
  # It reads only the project's index.json and starts no guest. It prints nothing for a project without a
  # session, and never fails the Claude Code session: errors go to $RAX_HOME/hook.log.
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
        stdout.write(summary(index, knowledge_files(project)))
      rescue StandardError => e
        log(home, e)
      end
      0
    end

    # The project's knowledge files, .rax/*.rb (D-0021), by name.
    def knowledge_files(project)
      dir = File.join(project, ".rax")
      return [] unless File.lstat(dir).directory?

      Dir.glob("*.rb", base: dir).sort
    rescue SystemCallError
      []
    end

    def summary(index, knowledge = [])
      session = index.is_a?(Hash) && index["turns"].is_a?(Integer) && index["turns"].positive?
      return "" unless session || knowledge.any?

      lines = []
      if knowledge.any?
        shown = knowledge.first(MAX_ITEMS).map { clean(_1) }.join(", ")
        more = knowledge.size > MAX_ITEMS ? ", and #{knowledge.size - MAX_ITEMS} more" : ""
        lines << "This project keeps Ruby knowledge in .rax, loaded into the ruby tool's session: #{shown}#{more}."
      end
      return lines.join("\n") + "\n" unless session

      lines << "This project has a persistent Ruby session (the ruby tool): #{index['turns']} turns so far, " \
               "last at #{clean(index['updated_at'])}."
      lines << list("values", index["values"]) { |v| "#{v['name']} (#{[v['class'], v['size']].compact.join(', ')})" }
      lines << list("methods", index["methods"]) { |m| "#{m['name']}/#{m['arity']}#{m['at'] ? " #{m['at']}" : ''}" }
      lines << list("classes and modules", index["modules"]) { |m| "#{m['kind']} #{m['name']}" }
      lines << list("not kept across restarts", index["losses"]) { |l| l["name"].to_s }
      lines << "These are still defined in the session; use them from the ruby tool instead of recomputing them."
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

    def log(home, error)
      Dir.mkdir(home, 0o700) unless File.directory?(home)
      File.open(File.join(home, "hook.log"), File::WRONLY | File::APPEND | File::CREAT, 0o600) do |f|
        f.puts("#{Time.now.utc.strftime('%FT%TZ')} session-start: #{error.class}: #{error.message}")
      end
    rescue SystemCallError
      nil
    end
  end
end
