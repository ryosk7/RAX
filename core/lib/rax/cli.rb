# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("..", __dir__)) unless $LOAD_PATH.include?(File.expand_path("..", __dir__))

module Rax
  # The `rax` command (design 10): what bin/rax runs.
  module CLI
    USAGE = <<~TEXT
      usage: rax <command>
        ruby [-e CODE] [--timeout S]
                              run Ruby in this project's persistent session (CODE, or stdin) and print what it did
        setup codex|claude    let the agent run `rax ruby` (a rule or settings) and tell it what for (AGENTS.md, CLAUDE.md)
        setup claude --project [dir]
                              the same for Claude Code in one project only (.claude/settings.local.json, CLAUDE.md)
        setup claude [--project [dir]] --handoff
                              also hand a turn to a subagent once the context reaches 100k tokens (slower turns)
        host PROJECT          the process that owns a project's session; entries start it when it is not running
        stop [dir]            stop the host of the project at dir, so the next call starts one with the current code
        undo [dir]            put back the files the latest turn with writes changed in the project at dir
        hook session-start    print the project's session summary (the agents' SessionStart hook)
        hook user-prompt-submit
                              at a large context, ask for the turn in a subagent (the --handoff hook)
        doctor                check the requirements and run a contained test turn
        reset [dir]           archive the session of the project at dir (default: here) and start empty
        version               print the version
    TEXT

    module_function

    def main(argv)
      command, *rest = argv
      case command
      when "ruby"
        ruby(rest)
      when "host"
        return usage unless rest.size == 1

        require "rax/host"
        Host.serve(project: rest.first, idle_s: (ENV["RAX_HOST_IDLE_S"] || Host::IDLE_S).to_f)
      when "setup"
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
      when "hook"
        case rest
        in ["session-start"]
          require "rax/hook"
          Hook.session_start
        in ["user-prompt-submit"]
          require "rax/handoff"
          Handoff.user_prompt_submit
        else usage
        end
      when "doctor"
        require "rax/doctor"
        Doctor.run
      when "reset"
        reset(rest.first || Dir.pwd)
      when "undo"
        undo(rest.first || Dir.pwd)
      when "stop"
        return usage if rest.size > 1

        stop(rest.first || Dir.pwd)
      when "version", "--version"
        require "rax/session"
        puts "rax #{VERSION} (Ruby #{RUBY_VERSION})"
        0
      else
        usage
      end
    end

    def usage
      $stderr.write(USAGE)
      2
    end

    # `rax ruby`: the entry any agent reaches from its shell (D-0026). The code comes from -e or stdin.
    def ruby(args)
      code = nil
      timeout = nil
      until args.empty?
        case (arg = args.shift)
        when "-e" then code = args.shift or return usage
        when "--timeout" then timeout = Integer(args.shift.to_s, exception: false) or return usage
        else return usage
        end
      end
      code ||= $stdin.read
      print_reply { client(Dir.pwd).run(code, timeout_s: timeout) }
    end

    def undo(dir) = print_reply { client(dir).undo }

    def stop(dir)
      require "rax/client"
      project = Store.project_root(dir)
      running = Client.new(project: project).stop
      puts(running ? "stopped the host of #{project}" : "no host was running for #{project}")
      0
    end
    def reset(dir) = print_reply { client(dir).reset }

    def client(dir)
      require "rax/client"
      Client.new(project: Store.project_root(dir))
    end

    def print_reply
      reply = yield
      text = reply.text
      $stdout.write(text.end_with?("\n") || text.empty? ? text : "#{text}\n")
      reply.error ? 1 : 0
    rescue HostUnavailable => e
      warn "rax: #{e.message}"
      1
    end
  end
end

exit(Rax::CLI.main(ARGV)) if $PROGRAM_NAME == __FILE__
