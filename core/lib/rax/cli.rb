# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("..", __dir__)) unless $LOAD_PATH.include?(File.expand_path("..", __dir__))

module Rax
  # The `rax` command (design 10): what the plugin's bin/rax runs.
  module CLI
    USAGE = <<~TEXT
      usage: rax <command>
        ruby [-e CODE] [--timeout S]
                              run Ruby in this project's persistent session (CODE, or stdin) and print what it did
        mcp                   the MCP server Claude Code starts (stdio)
        setup codex|claude    let the agent run `rax ruby` (a rule or settings) and tell it what for (AGENTS.md, CLAUDE.md)
        host PROJECT          the process that owns a project's session; entries start it when it is not running
        undo [dir]            put back the files the latest turn with writes changed in the project at dir
        hook session-start    print the project's session summary (Claude Code's SessionStart hook)
        doctor                check the requirements and run a contained test turn
        reset [dir]           archive the session of the project at dir (default: here) and start empty
        version               print the version
    TEXT

    module_function

    def main(argv)
      command, *rest = argv
      case command
      when "mcp"
        require "rax/mcp"
        MCP.new.run
        0
      when "ruby"
        ruby(rest)
      when "host"
        return usage unless rest.size == 1

        require "rax/host"
        Host.serve(project: rest.first, idle_s: (ENV["RAX_HOST_IDLE_S"] || Host::IDLE_S).to_f)
      when "setup"
        return usage unless rest == ["codex"] || rest == ["claude"]

        require "rax/setup"
        rest.first == "codex" ? Setup.codex : Setup.claude
      when "hook"
        return usage unless rest == ["session-start"]

        require "rax/hook"
        Hook.session_start
      when "doctor"
        require "rax/doctor"
        Doctor.run
      when "reset"
        reset(rest.first || Dir.pwd)
      when "undo"
        undo(rest.first || Dir.pwd)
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
