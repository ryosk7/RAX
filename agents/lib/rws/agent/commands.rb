# frozen_string_literal: true

require "rws/cli"

module RWS
  module Agent
    # What agents need from the rws command, added to it by rws/extension.rb: `setup` writes an agent's
    # settings and instructions, `hook` is what those settings run, and `rws` prints its result as the report
    # made for a model (observation.rb).
    module Commands
      SETUP_USAGE = <<~TEXT
        setup codex|claude    let the agent run `rws` (a rule or settings) and tell it what for (AGENTS.md, CLAUDE.md)
        setup claude --project [dir]
                              the same for Claude Code in one project only (.claude/settings.local.json, CLAUDE.md)
      TEXT
      HOOK_USAGE = <<~TEXT
        hook session-start    print the project's session summary (the agents' SessionStart hook)
        hook after-search     add the definitions a search in the shell did not show (Claude Code's PostToolUse hook)
      TEXT
      HINT = "for Codex: rws setup codex"
      # Layer 2 names nothing of this checkout or gem; this says where its box Ruby comes from.
      BOX_HINT = "rws needs the box Ruby: build it with #{File.expand_path('../../../../box/build-ruby', __dir__)}, or set RWS_RUBY to its ruby"

      module_function

      def install
        CLI.hint = HINT
        CLI.box_hint = BOX_HINT
        CLI.printer = method(:print_observation)
        CLI.add_command("setup", SETUP_USAGE) { setup(_1) }
        CLI.add_command("hook", HOOK_USAGE) { hook(_1) }
      end

      def setup(rest)
        require "rws/agent/setup"
        require "rws/store"
        case rest
        in ["codex"] then Setup.codex
        in ["claude"] then Setup.claude
        in ["claude", "--project", *dir] if dir.size <= 1 then Setup.claude_project(Store.project_root(dir.first || Dir.pwd))
        else CLI.usage
        end
      end

      # `rws` for an agent's model: the turn's Result printed as the observation, which says what the turn did
      # and what it defined.
      def print_observation(result)
        require "rws/agent/observation"
        text = Observation.render(result, Limits.default)
        text = [text, CLI.missing_box_hint].compact.join("\n") if result.status == "unavailable"
        $stdout.write(text.end_with?("\n") || text.empty? ? text : "#{text}\n")
        result.failed? ? 1 : 0
      end

      def hook(rest)
        case rest
        in ["session-start"]
          require "rws/agent/hook"
          Hook.session_start
        in ["after-search"]
          require "rws/agent/hook"
          Hook.after_search
        else CLI.usage
        end
      end
    end
  end
end
