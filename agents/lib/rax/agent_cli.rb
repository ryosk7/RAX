# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("..", __dir__)) unless $LOAD_PATH.include?(File.expand_path("..", __dir__))
require "rax/cli"

module Rax
  # What bin/rax runs (D-0029): the session's command (core/lib/rax/cli.rb) and, outside it, what agents need:
  # `setup` writes an agent's settings and instructions, `hook` is what those settings run.
  module AgentCLI
    USAGE = CLI::USAGE + <<~TEXT.gsub(/^/, "  ")
      setup codex|claude    let the agent run `rax ruby` (a rule or settings) and tell it what for (AGENTS.md, CLAUDE.md)
      setup claude --project [dir]
                            the same for Claude Code in one project only (.claude/settings.local.json, CLAUDE.md)
      setup claude [--project [dir]] --handoff
                            also hand a turn to a subagent once the context reaches 100k tokens (slower turns)
      hook session-start    print the project's session summary (the agents' SessionStart hook)
      hook user-prompt-submit
                            at a large context, ask for the turn in a subagent (the --handoff hook)
    TEXT
    HINT = "for Codex: rax setup codex"
    # The session's own message names nothing of this checkout; this says where its box Ruby comes from.
    BOX_HINT = "rax needs the box Ruby: build it with box/build-ruby, or set RAX_RUBY to its ruby"

    module_function

    def main(argv)
      command, *rest = argv
      case command
      when "setup" then setup(rest)
      when "hook" then hook(rest)
      when "ruby" then ruby(rest)
      when "doctor"
        status = CLI.main(argv)
        (hint = box_hint) && puts(hint)
        status
      when *CLI::COMMANDS
        CLI.hint = HINT
        CLI.main(argv)
      else usage
      end
    end

    def setup(rest)
      require "rax/setup"
      require "rax/store"
      case rest
      in ["codex"] then Setup.codex
      in ["claude"] then Setup.claude
      in ["claude", "--handoff"] then Setup.claude(handoff: true)
      in ["claude", "--project", *dir, "--handoff"] if dir.size <= 1
        Setup.claude_project(Store.project_root(dir.first || Dir.pwd), handoff: true)
      in ["claude", "--project", *dir] if dir.size <= 1 then Setup.claude_project(Store.project_root(dir.first || Dir.pwd))
      else usage
      end
    end

    # `rax ruby` for an agent's model: the same turn as the session's command runs, printed as the observation
    # (observation.rb), which says what the turn did and what it defined.
    def ruby(args)
      require "rax/client"
      require "rax/observation"
      parsed = CLI.ruby_args(args) or return usage
      code, timeout = parsed
      result = CLI.client(Dir.pwd).run(code, timeout_s: timeout)
      text = Observation.render(result, Limits.load(File.join(Store.home, "config.json")))
      text = [text, box_hint].compact.join("\n") if result.status == "unavailable"
      $stdout.write(text.end_with?("\n") || text.empty? ? text : "#{text}\n")
      result.failed? ? 1 : 0
    rescue HostUnavailable => e
      CLI.hint = HINT
      CLI.unavailable(e)
    end

    # BOX_HINT when this Ruby, the one the host runs on too, has no restricted Ruby::Box; else nil.
    def box_hint(check_box: -> { Guest.check! })
      require "rax/guest"
      check_box.call
      nil
    rescue ContainmentUnavailable
      BOX_HINT
    end

    def hook(rest)
      case rest
      in ["session-start"]
        require "rax/hook"
        Hook.session_start
      in ["user-prompt-submit"]
        require "rax/handoff"
        Handoff.user_prompt_submit
      else usage
      end
    end

    def usage
      $stderr.write(USAGE)
      2
    end
  end
end

exit(Rax::AgentCLI.main(ARGV)) if $PROGRAM_NAME == __FILE__
