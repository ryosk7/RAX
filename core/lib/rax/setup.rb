# frozen_string_literal: true

require "fileutils"
require "json"

module Rax
  # `rax setup codex|claude` (D-0026, D-0027): all an agent needs, and the only way RAX is installed. One setting lets
  # `rax ruby` run outside the agent's own sandbox without a prompt (the box is the boundary), a few lines in
  # AGENTS.md or CLAUDE.md say what it is for, and the SessionStart hook tells each session what the project's
  # session holds. Running it again rewrites them in place; the person's other settings stay as they are.
  module Setup
    BIN = File.expand_path("../../../bin/rax", __dir__)
    BEGIN_MARK = "<!-- rax: begin -->"
    END_MARK = "<!-- rax: end -->"

    GUIDE = <<~MD
      ## Ruby session (RAX)

      `rax ruby -e 'CODE'` runs Ruby in this project's persistent CRuby session; locals, methods and classes stay for
      later calls. The working directory is the project: read and edit its files with File, Dir and Prism (`.git` is
      read-only), and `rax undo` puts the latest call's writes back. Use it instead of a shell pipeline when a task
      reads, counts, ranks or edits across many files: do the whole task in one call and print only the result. It
      has no network and starts no processes. Keep knowledge worth reusing as Ruby in `.rax/<topic>.rb` (loaded at
      every session start); `keep "note"` keeps a short note for later sessions and after a compaction.
    MD

    HOOK = { "type" => "command", "command" => "#{BIN} hook session-start", "timeout" => 10 }.freeze

    module_function

    def codex(home: ENV["CODEX_HOME"].to_s.empty? ? File.join(Dir.home, ".codex") : ENV["CODEX_HOME"], out: $stdout)
      rules = File.join(home, "rules", "rax.rules")
      FileUtils.mkdir_p(File.dirname(rules))
      File.write(rules, "# Written by rax setup codex: `rax ruby` runs outside Codex's sandbox; the box contains it.\n" \
                        "prefix_rule(pattern = [[\"rax\", #{BIN.dump}], [\"ruby\", \"undo\"]], decision = \"allow\")\n")
      agents = File.join(home, "AGENTS.md")
      write_guide(agents)
      hooks_path = File.join(home, "hooks.json")
      hooks = File.exist?(hooks_path) ? JSON.parse(File.read(hooks_path)) : {}
      add_hook!(hooks)
      File.write(hooks_path, JSON.pretty_generate(hooks) + "\n")
      out.puts("wrote #{rules}\nwrote the RAX section of #{agents}\nwrote the SessionStart hook in #{hooks_path} " \
               "(Codex asks once to trust it)")
      out.puts("put #{File.dirname(BIN)} on PATH so that `rax` is found") unless on_path?
      0
    end

    # Claude Code: `rax ruby` and `rax undo` allowed without a prompt and excluded from its Bash sandbox, and the
    # SessionStart hook, in settings.json; the guide in CLAUDE.md.
    CLAUDE_COMMANDS = ["rax ruby", "rax undo"].freeze

    def claude(home: ENV["CLAUDE_CONFIG_DIR"].to_s.empty? ? File.join(Dir.home, ".claude") : ENV["CLAUDE_CONFIG_DIR"],
               out: $stdout)
      FileUtils.mkdir_p(home)
      settings_path = File.join(home, "settings.json")
      settings = File.exist?(settings_path) ? JSON.parse(File.read(settings_path)) : {}
      claude_settings!(settings)
      File.write(settings_path, JSON.pretty_generate(settings) + "\n")
      write_guide(File.join(home, "CLAUDE.md"))
      out.puts("wrote the RAX entries of #{settings_path}\nwrote the RAX section of #{File.join(home, 'CLAUDE.md')}")
      out.puts("put #{File.dirname(BIN)} on PATH so that `rax` is found") unless on_path?
      0
    end

    def claude_settings!(settings)
      allow = ((settings["permissions"] ||= {})["allow"] ||= [])
      CLAUDE_COMMANDS.each { |c| allow << "Bash(#{c} *)" unless allow.include?("Bash(#{c} *)") }
      excluded = ((settings["sandbox"] ||= {})["excludedCommands"] ||= [])
      CLAUDE_COMMANDS.each { |c| excluded << "#{c} *" unless excluded.include?("#{c} *") }
      add_hook!(settings)
    end

    # Claude Code's settings.json and Codex's hooks.json take hooks in the same shape.
    def add_hook!(config)
      groups = ((config["hooks"] ||= {})["SessionStart"] ||= [])
      present = groups.any? { |g| Array(g["hooks"]).any? { |h| h["command"].to_s.end_with?("rax hook session-start") } }
      groups << { "hooks" => [HOOK.dup] } unless present
      config
    end

    def write_guide(path)
      text = File.exist?(path) ? File.read(path) : ""
      block = "#{BEGIN_MARK}\n#{GUIDE}#{END_MARK}\n"
      text = if text.include?(BEGIN_MARK) && text.include?(END_MARK)
               text.sub(/#{Regexp.escape(BEGIN_MARK)}.*?#{Regexp.escape(END_MARK)}\n?/m) { block }
             else
               [text.empty? || text.end_with?("\n\n") ? text : "#{text.chomp}\n\n", block].join
             end
      File.write(path, text)
    end

    def on_path?
      ENV["PATH"].to_s.split(File::PATH_SEPARATOR).any? { File.expand_path(_1) == File.dirname(BIN) }
    end
  end
end
