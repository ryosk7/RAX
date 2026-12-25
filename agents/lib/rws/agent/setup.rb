# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"

module RWS
  module Agent
    # `rws setup codex|claude`: all an agent needs, and the only way rws is installed. One setting lets
    # `rws` run outside the agent's own sandbox without a prompt (the box is the boundary), a few lines in
    # AGENTS.md or CLAUDE.md say what it is for, and the SessionStart hook tells each session what the project's
    # session holds. Running it again rewrites them in place; the user's other settings stay as they are.
    module Setup
      BIN = File.expand_path("../../../../bin/rws", __dir__)
      BEGIN_MARK = "<!-- rws: begin -->"
      END_MARK = "<!-- rws: end -->"

      GUIDE = <<~'MD'
        ## Ruby session (rws)

        `rws` runs the Ruby on its standard input in this project's persistent CRuby session; locals, methods and classes
        stay for later calls. The working directory is the project, `.git` is read-only, and `rws undo` puts the latest
        call's writes back.

            rws <<'EOF'
            edit("src/a.c", "old text", "new text")  # replaces the one place with exactly this text, or raises
            Dir["src/**/*.c"].sum { |f| File.read(f).scan(/\bname\b/).size }
            EOF

        Always use `rws` where you would write a script or change a file, in any language and also for a single file: edits,
        counts, rankings, changes across many files. Do not use python3, perl, sed -i or the Edit and Write tools for that.
        Use python3 only to run the project's own Python or when a Python-only library is needed. Do several steps in one call
        and print only what you need. The answer already shows the lines a call changed and the shape of large new values, so do
        not run `git diff` or print samples only to check that. A search or a look at some lines that one `grep` or `sed -n`
        does stays in the shell, and so do builds, tests and git: `rws` starts no processes and has no network.
        Keep knowledge worth reusing as Ruby in `.rws/<topic>.rb` (loaded at every session start).
      MD

      # Codex keeps every command with a heredoc in its sandbox, where rws cannot run: there the code is an argument.
      CODEX_GUIDE = GUIDE.sub("`rws` runs the Ruby on its standard input in", "`rws -e 'CODE'` runs Ruby in")
                         .sub("rws <<'EOF'\n", "rws -e '\n").sub("    EOF\n") { "    '\n\nWrite a single quote in the code as `'\\''`.\n" }.freeze

      HOOK = { "type" => "command", "command" => "#{BIN} hook session-start", "timeout" => 10 }.freeze
      SEARCH_HOOK = { "type" => "command", "command" => "#{BIN} hook after-search", "timeout" => 5 }.freeze

      module_function

      def codex(home: ENV["CODEX_HOME"].to_s.empty? ? File.join(Dir.home, ".codex") : ENV["CODEX_HOME"], out: $stdout)
        rules = File.join(home, "rules", "rws.rules")
        FileUtils.mkdir_p(File.dirname(rules))
        File.write(rules, "# Written by rws setup codex: `rws -e` runs outside Codex's sandbox; the box contains it.\n" \
                          "prefix_rule(pattern = [[\"rws\", #{BIN.dump}], [\"-e\", \"undo\"]], decision = \"allow\")\n")
        agents = File.join(home, "AGENTS.md")
        write_guide(agents, CODEX_GUIDE)
        hooks_path = File.join(home, "hooks.json")
        hooks = File.exist?(hooks_path) ? JSON.parse(File.read(hooks_path)) : {}
        add_hook!(hooks)
        File.write(hooks_path, JSON.pretty_generate(hooks) + "\n")
        out.puts("wrote #{rules}\nwrote the rws section of #{agents}\nwrote the SessionStart hook in #{hooks_path} " \
                 "(Codex asks once to trust it)")
        out.puts("put #{File.dirname(BIN)} on PATH so that `rws` is found") unless on_path?
        0
      end

      # Claude Code: `rws` with code on stdin and `rws undo` allowed without a prompt, and the SessionStart hook, in
      # settings.json; the guide in CLAUDE.md. A rule without `*` allows the command with no arguments, with or without
      # a heredoc, so `rws reset` and the others still ask. excludedCommands takes them out of Claude Code's own sandbox,
      # but 2.1.352 never takes a command with a heredoc out.
      CLAUDE_COMMANDS = ["rws", "rws -e *", "rws --timeout *", "rws undo *"].freeze

      def claude(home: ENV["CLAUDE_CONFIG_DIR"].to_s.empty? ? File.join(Dir.home, ".claude") : ENV["CLAUDE_CONFIG_DIR"],
                 out: $stdout)
        FileUtils.mkdir_p(home)
        settings_path = File.join(home, "settings.json")
        settings = File.exist?(settings_path) ? JSON.parse(File.read(settings_path)) : {}
        claude_settings!(settings)
        File.write(settings_path, JSON.pretty_generate(settings) + "\n")
        write_guide(File.join(home, "CLAUDE.md"))
        out.puts("wrote the rws entries of #{settings_path}\nwrote the rws section of #{File.join(home, 'CLAUDE.md')}")
        out.puts("put #{File.dirname(BIN)} on PATH so that `rws` is found") unless on_path?
        0
      end

      # Claude Code in one project only: the same entries in the project's .claude/settings.local.json (the user's
      # own settings for the project, which Claude Code keeps out of git) and the guide in the project's CLAUDE.md.
      def claude_project(project, out: $stdout)
        settings_path = File.join(project, ".claude", "settings.local.json")
        FileUtils.mkdir_p(File.dirname(settings_path))
        settings = File.exist?(settings_path) ? JSON.parse(File.read(settings_path)) : {}
        claude_settings!(settings)
        File.write(settings_path, JSON.pretty_generate(settings) + "\n")
        guide = File.join(project, "CLAUDE.md")
        write_guide(guide)
        ignore_local_settings(project)
        out.puts("wrote the rws entries of #{settings_path}\nwrote the rws section of #{guide}")
        out.puts("put #{File.dirname(BIN)} on PATH so that `rws` is found") unless on_path?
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

      def claude_settings!(settings)
        allow = ((settings["permissions"] ||= {})["allow"] ||= [])
        CLAUDE_COMMANDS.each { |c| allow << "Bash(#{c})" unless allow.include?("Bash(#{c})") }
        excluded = ((settings["sandbox"] ||= {})["excludedCommands"] ||= [])
        CLAUDE_COMMANDS.each { |c| excluded << c unless excluded.include?(c) }
        add_hook!(settings)
        %w[PostToolUse PostToolUseFailure].each { add_hook!(settings, _1, SEARCH_HOOK, "Bash|Grep") }
        settings
      end

      # Claude Code's settings.json and Codex's hooks.json take hooks in the same shape. A hook of rws is
      # written in place where one is there (its command names this checkout's bin/rws, which may have moved), added
      # where none is.
      def add_hook!(config, event = "SessionStart", hook = HOOK, matcher = nil)
        groups = ((config["hooks"] ||= {})[event] ||= [])
        found = groups.flat_map { Array(_1["hooks"]) }.select { _1["command"].to_s.end_with?(hook["command"].delete_prefix(File.dirname(BIN) + "/")) }
        found.each { _1.replace(hook.dup) }
        groups << { "matcher" => matcher, "hooks" => [hook.dup] }.compact if found.empty?
        config
      end

      def write_guide(path, guide = GUIDE)
        text = File.exist?(path) ? File.read(path) : ""
        block = "#{BEGIN_MARK}\n#{guide}#{END_MARK}\n"
        text = if text.include?(BEGIN_MARK) && text.include?(END_MARK)
                 text.sub(/#{Regexp.escape(BEGIN_MARK)}.*?#{Regexp.escape(END_MARK)}\n?/m) { block }
               else
                 [text.empty? || text.end_with?("\n\n") ? text : "#{text.chomp}\n\n", block].join
               end
        File.write(path, text)
      end

      # True when `rws` on PATH is this checkout's, directly or through a link, or the command RubyGems made for the gem.
      def on_path?
        bin = File.realpath(BIN)
        ENV["PATH"].to_s.split(File::PATH_SEPARATOR).any? do |dir|
          candidate = File.join(File.expand_path(dir), "rws")
          File.executable?(candidate) && (File.realpath(candidate) == bin || File.read(candidate).match?(/\bGem\.activate\w*\('rws', 'rws'/))
        rescue SystemCallError
          false
        end
      end
    end
  end
end
