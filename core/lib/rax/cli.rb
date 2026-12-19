# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("..", __dir__)) unless $LOAD_PATH.include?(File.expand_path("..", __dir__))

module Rax
  # The `rax` command (design 10): what the plugin's bin/rax runs.
  module CLI
    USAGE = <<~TEXT
      usage: rax <command>
        mcp                   the MCP server Claude Code starts (stdio)
        hook session-start    print the project's session summary (Claude Code's SessionStart hook)
        doctor                check the requirements and run a contained test turn
        reset [dir]           archive the session of the project at dir (default: here) and start empty
        run [options]         RAX's own loop with a local model (rax run --help)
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
      when "hook"
        return usage unless rest == ["session-start"]

        require "rax/hook"
        Hook.session_start
      when "doctor"
        require "rax/doctor"
        Doctor.run
      when "reset"
        reset(rest.first || Dir.pwd)
      when "run"
        require "rax/loop"
        Loop.cli(rest)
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

    def reset(dir)
      require "rax/session"
      session = Session.new(project: Store.project_root(dir))
      if session.ephemeral?
        warn "rax: another session owns this project's Ruby session; close that Claude Code session first"
        return 1
      end
      puts session.reset.text
      0
    ensure
      session&.close
    end
  end
end

exit(Rax::CLI.main(ARGV)) if $PROGRAM_NAME == __FILE__
