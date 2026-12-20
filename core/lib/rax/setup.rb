# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"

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
      has no network and starts no processes. For Ruby code, `Code` answers from Prism in one call, with every file
      read: `Code.defs(:name)` (or a Regexp), `Code.calls(:name)`, `Code.consts(:Name)`, `Code.comments(/TODO/)`,
      each with `under: "dir"`, and `Code.rename(:old, :new)` renames a method's definitions and calls and nothing
      else. Keep knowledge worth reusing as Ruby in `.rax/<topic>.rb` (loaded at every session start); `keep "note"`
      keeps a short note for later sessions and after a compaction.
    MD

    HOOK = { "type" => "command", "command" => "#{BIN} hook session-start", "timeout" => 10 }.freeze
    # Claude Code's hooks that keep the record of the work (rax-memory.md 3): event => command.
    WORK_HOOKS = {
      "UserPromptSubmit" => "#{BIN} record", "PostToolUse" => "#{BIN} record", "PostToolUseFailure" => "#{BIN} record",
      "PreCompact" => "#{BIN} hook pre-compact", "PostCompact" => "#{BIN} record",
    }.freeze
    # The smallest auto-compaction window Claude Code takes; proposed, written only when asked (rax-memory.md 6).
    WINDOW = 100_000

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
    CLAUDE_COMMANDS = ["rax ruby", "rax undo", "rax work"].freeze

    def claude(home: ENV["CLAUDE_CONFIG_DIR"].to_s.empty? ? File.join(Dir.home, ".claude") : ENV["CLAUDE_CONFIG_DIR"],
               out: $stdout, window: nil)
      FileUtils.mkdir_p(home)
      settings_path = File.join(home, "settings.json")
      settings = File.exist?(settings_path) ? JSON.parse(File.read(settings_path)) : {}
      claude_settings!(settings, window: window)
      File.write(settings_path, JSON.pretty_generate(settings) + "\n")
      write_guide(File.join(home, "CLAUDE.md"))
      out.puts("wrote the RAX entries of #{settings_path}\nwrote the RAX section of #{File.join(home, 'CLAUDE.md')}")
      window_note(settings, window, out)
      out.puts("put #{File.dirname(BIN)} on PATH so that `rax` is found") unless on_path?
      0
    end

    def window_note(settings, window, out)
      if window
        out.puts("set autoCompactWindow to #{window}: the context is compacted once it holds that many tokens")
      elsif settings["autoCompactWindow"].nil?
        out.puts("RAX records the work, so the context can be compacted early without losing it; to do so, run " \
                 "this again with --window #{WINDOW} (Claude Code's autoCompactWindow)")
      end
    end

    # Claude Code in one project only: the same entries in the project's .claude/settings.local.json (the person's
    # own settings for the project, which Claude Code keeps out of git) and the guide in the project's CLAUDE.md.
    def claude_project(project, out: $stdout, window: nil)
      settings_path = File.join(project, ".claude", "settings.local.json")
      FileUtils.mkdir_p(File.dirname(settings_path))
      settings = File.exist?(settings_path) ? JSON.parse(File.read(settings_path)) : {}
      File.write(settings_path, JSON.pretty_generate(claude_settings!(settings, window: window)) + "\n")
      guide = File.join(project, "CLAUDE.md")
      write_guide(guide)
      ignore_local_settings(project)
      out.puts("wrote the RAX entries of #{settings_path}\nwrote the RAX section of #{guide}")
      window_note(settings, window, out)
      out.puts("put #{File.dirname(BIN)} on PATH so that `rax` is found") unless on_path?
      0
    end

    # settings.local.json names this checkout's path: it stays out of git through the repository's own exclude file.
    # Asks git for the file, so a worktree's shared one is found.
    def ignore_local_settings(project)
      out, status = Open3.capture2("git", "-C", project, "rev-parse", "--path-format=absolute", "--git-path", "info/exclude",
                                   err: File::NULL)
      return unless status.success?

      exclude = out.chomp
      FileUtils.mkdir_p(File.dirname(exclude))
      lines = File.exist?(exclude) ? File.readlines(exclude, chomp: true) : []
      File.write(exclude, [*lines, ".claude/settings.local.json"].join("\n") + "\n") unless lines.include?(".claude/settings.local.json")
    end

    def claude_settings!(settings, window: nil)
      allow = ((settings["permissions"] ||= {})["allow"] ||= [])
      CLAUDE_COMMANDS.each { |c| allow << "Bash(#{c} *)" unless allow.include?("Bash(#{c} *)") }
      excluded = ((settings["sandbox"] ||= {})["excludedCommands"] ||= [])
      CLAUDE_COMMANDS.each { |c| excluded << "#{c} *" unless excluded.include?("#{c} *") }
      WORK_HOOKS.each { |event, command| add_command_hook!(settings, event, command) }
      settings["autoCompactWindow"] = window if window
      add_hook!(settings)
    end

    # One command hook for an event, added once.
    def add_command_hook!(config, event, command)
      groups = ((config["hooks"] ||= {})[event] ||= [])
      tail = command.delete_prefix("#{BIN} ")
      present = groups.any? { |g| Array(g["hooks"]).any? { |h| h["command"].to_s.end_with?("rax #{tail}") } }
      groups << { "hooks" => [{ "type" => "command", "command" => command, "timeout" => 10 }] } unless present
      config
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

    # True when `rax` on PATH is this checkout's, directly or through a link.
    def on_path?
      bin = File.realpath(BIN)
      ENV["PATH"].to_s.split(File::PATH_SEPARATOR).any? do |dir|
        candidate = File.join(File.expand_path(dir), "rax")
        File.executable?(candidate) && File.realpath(candidate) == bin
      rescue SystemCallError
        false
      end
    end
  end
end
