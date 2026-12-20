# frozen_string_literal: true

require "json"
require "rax/store"
require "rax/knowledge"
require "rax/terminal"
require "rax/work_index"

module Rax
  # `rax hook session-start` (design 10.1): tells the model in a few lines what the project's Ruby session holds.
  # It reads only the project's index.json and starts no guest. It prints nothing for a project without a
  # session, and never fails the agent's session: errors go to $RAX_HOME/hook.log.
  module Hook
    MAX_LINES = 40
    MAX_ITEMS = 12
    # A context that replaces one whose work went on (rax-memory.md 5) gets the work's index; a new one does not.
    WORK_SOURCES = %w[compact clear resume].freeze
    # What Claude Code's compaction summary is asked to keep and to leave out (rax-memory.md 6).
    COMPACT_INSTRUCTIONS = <<~TEXT
      RAX keeps a record of this work outside the context: every prompt of the person, verbatim, and every tool call
      with its input and output. After this compaction the new context receives an index computed from that record
      (the prompts, the files changed, the last steps), and any detail can be read back with `rax work show ID`.
      So keep the summary short: what is in progress now, the next step, and what is still uncertain or unverified.
      Leave out file contents, tool outputs, command lines, the person's words and the list of changed files: the
      record has them exactly.
    TEXT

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
        store = Store.new(home, project)
        text = summary(store.read_index, Knowledge.note(project))
        work = WORK_SOURCES.include?(input["source"]) ? Work::Index.text(Work::Log.new(store), session: input["session_id"]) : ""
        text = [work, text].reject(&:empty?).join("\n")
        stdout.write(JSON.generate(output(text)) + "\n") unless text.empty?
      rescue StandardError => e
        log(home, e)
      end
      0
    end

    # `rax hook pre-compact`: records the compaction and gives the summary its instructions (stdout). Only for a
    # project whose work is recorded; never blocks the compaction.
    def pre_compact(stdin: $stdin, stdout: $stdout, env: ENV)
      home = Store.home(env)
      begin
        input = JSON.parse(stdin.read.to_s)
        input = {} unless input.is_a?(Hash)
        step = Work.record(input, home: home)
        stdout.write(COMPACT_INSTRUCTIONS) if step
      rescue StandardError => e
        log(home, e)
      end
      0
    end

    # `rax record`: one hook event into the record of the work. Never fails the agent's session.
    def record(stdin: $stdin, env: ENV)
      home = Store.home(env)
      begin
        input = JSON.parse(stdin.read.to_s)
        Work.record(input, home: home) if input.is_a?(Hash)
      rescue StandardError => e
        log(home, e)
      end
      0
    end

    # Claude Code and Codex both read hook output as JSON whose additionalContext reaches the model; it is printed at
    # startup, on resume and after a compaction of the context.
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

    def log(home, error)
      Dir.mkdir(home, 0o700) unless File.directory?(home)
      File.open(File.join(home, "hook.log"), File::WRONLY | File::APPEND | File::CREAT, 0o600) do |f|
        f.puts("#{Time.now.utc.strftime('%FT%TZ')} hook: #{error.class}: #{error.message}")
      end
    rescue SystemCallError
      nil
    end
  end
end
