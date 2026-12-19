# frozen_string_literal: true

require "fileutils"
require "json"

module Rax
  # `rax setup codex|claude` (D-0026): what an agent needs to reach the session from its shell. One setting lets
  # `rax ruby` run outside the agent's own sandbox without a prompt (the box is the boundary, as for the MCP server,
  # which runs outside it too), and a few lines in AGENTS.md or CLAUDE.md say what it is for. Running it again
  # rewrites them in place.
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
      has no network and starts no processes.
    MD

    module_function

    def codex(home: ENV["CODEX_HOME"].to_s.empty? ? File.join(Dir.home, ".codex") : ENV["CODEX_HOME"], out: $stdout)
      rules = File.join(home, "rules", "rax.rules")
      FileUtils.mkdir_p(File.dirname(rules))
      File.write(rules, "# Written by rax setup codex: `rax ruby` runs outside Codex's sandbox; the box contains it.\n" \
                        "prefix_rule(pattern = [[\"rax\", #{BIN.dump}], [\"ruby\", \"undo\"]], decision = \"allow\")\n")
      agents = File.join(home, "AGENTS.md")
      write_guide(agents)
      out.puts("wrote #{rules}\nwrote the RAX section of #{agents}")
      out.puts("put #{File.dirname(BIN)} on PATH so that `rax` is found") unless on_path?
      0
    end

    # Claude Code: `rax ruby` and `rax undo` allowed without a prompt and excluded from its Bash sandbox, in
    # settings.json; the guide in CLAUDE.md. The person's other settings stay as they are.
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
      settings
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
