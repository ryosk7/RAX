# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("..", __dir__)) unless $LOAD_PATH.include?(File.expand_path("..", __dir__))

module RWS
  # The session's command. It names no agent. An installed gem extends it, as RubyGems plugins
  # extend `gem`: its rws/extension.rb, found on the load path or in an installed gem, is loaded before a command
  # runs (the host loads none), and may add commands, print `ruby`'s results its own way, and add hints.
  module CLI
    COMMANDS = %w[ruby host stop undo doctor reset version --version].freeze
    EXTENSION = "rws/extension.rb"

    class << self
      # Added to the message of an entry that cannot reach the project's host.
      attr_accessor :hint
      # Said where this Ruby has no restricted Ruby::Box: where to get one.
      attr_accessor :box_hint
      # Prints the Result of `ruby` and returns the exit status; print_result when nil.
      attr_accessor :printer

      # The commands extensions added: name => [usage lines, callable(args) returning the exit status].
      def commands = (@commands ||= {})

      def add_command(name, usage, &run)
        raise ArgumentError, "rws #{name} is a command of its own" if COMMANDS.include?(name)

        commands[name] = [usage, run]
      end
    end

    USAGE = <<~TEXT
      usage: rws [--timeout S] <<'EOF'
             CODE
             EOF
        runs Ruby, read from stdin, in this project's persistent session, and prints its output, then its value;
        `rws -e CODE` does the same with the code as an argument, for an agent that cannot pass stdin

      or: rws <command>
        host PROJECT          the process that owns a project's session; entries start it when it is not running
        stop [dir]            stop the host of the project at dir, so the next call starts one with the current code
        undo [dir]            put back the files the latest turn with writes changed in the project at dir
        doctor                check the requirements and run a contained test turn
        reset [dir]           archive the session of the project at dir (default: here) and start empty
        version               print the version
    TEXT

    module_function

    def main(argv)
      command, *rest = argv
      load_extensions unless command == "host"
      if (added = CLI.commands[command])
        return added.last.call(rest)
      end

      case command
      when nil, "-e", "--timeout"
        ruby(argv)
      when "host"
        return usage unless rest.size == 1

        require "rws/host"
        Host.serve(project: rest.first, idle_s: Host::IDLE_S)
      when "doctor"
        require "rws/doctor"
        Doctor.run(hint: CLI.box_hint)
      when "reset"
        reset(rest.first || Dir.pwd)
      when "undo"
        undo(rest.first || Dir.pwd)
      when "stop"
        return usage if rest.size > 1

        stop(rest.first || Dir.pwd)
      when "version", "--version"
        require "rws/session"
        puts "rws #{VERSION} (Ruby #{RUBY_VERSION})"
        0
      else
        usage
      end
    end

    # Loads every rws/extension.rb once, in the order RubyGems finds them.
    def load_extensions
      return if @extensions_loaded

      @extensions_loaded = true
      Gem.find_files(EXTENSION).each { require _1 }
    end

    def usage
      $stderr.write(USAGE + CLI.commands.values.map { _1.first.gsub(/^/, "  ") }.join)
      2
    end

    # `rws` without a command: evaluates the code on stdin as the session's next turn and prints what Ruby would: the
    # output, then `=> value`, or the exception on stderr. The status is 1 when the turn failed. A heredoc brings any
    # code through the shell unchanged; `-e CODE`, whose quotes the code can break, is for an agent whose sandbox
    # keeps every command with a heredoc in.
    def ruby(args)
      timeout = args.shift(2).last if args.first == "--timeout"
      case args
      in [] then code = $stdin.tty? ? "" : $stdin.read
      in ["-e", code] then nil
      else return usage
      end
      return usage unless timeout.nil? || (timeout = Integer(timeout, exception: false))
      return usage if code.strip.empty?

      (CLI.printer || method(:print_result)).call(client(Dir.pwd).run(code, timeout_s: timeout))
    rescue HostUnavailable => e
      unavailable(e)
    end

    def print_result(result)
      require "rws/terminal"
      $stdout.write(Terminal.sanitize(result.stdout))
      $stderr.write(Terminal.sanitize(result.stderr))
      if result.ok?
        puts "=> #{Terminal.sanitize(result.value&.fetch('text', nil).to_s)}"
      elsif result.error
        warn Terminal.sanitize("#{result.error['class']}: #{result.error['message']}")
        Array(result.error["frames"]).each { warn "\tfrom #{Terminal.sanitize(_1)}" }
      else
        warn "rws: #{Terminal.sanitize(result.message || "turn #{result.turn} #{result.status}: #{result.limit}")}"
        (hint = missing_box_hint) && warn("rws: #{hint}")
      end
      result.ok? ? 0 : 1
    end

    # box_hint when this Ruby, the one the host runs on too, has no restricted Ruby::Box; else nil.
    def missing_box_hint(check_box: -> { Guest.check! })
      return nil unless CLI.box_hint

      require "rws/guest"
      check_box.call
      nil
    rescue ContainmentUnavailable
      CLI.box_hint
    end

    def undo(dir) = print_reply { client(dir).undo }

    def stop(dir)
      require "rws/client"
      project = Store.project_root(dir)
      running = Client.new(project: project).stop
      puts(running ? "stopped the host of #{project}" : "no host was running for #{project}")
      0
    end
    def reset(dir) = print_reply { client(dir).reset }

    def client(dir)
      require "rws/client"
      Client.new(project: Store.project_root(dir))
    end

    def print_reply
      reply = yield
      text = reply.text
      $stdout.write(text.end_with?("\n") || text.empty? ? text : "#{text}\n")
      reply.error ? 1 : 0
    rescue HostUnavailable => e
      unavailable(e)
    end

    def unavailable(error)
      warn "rws: #{error.message}#{" (#{CLI.hint})" if CLI.hint}"
      1
    end
  end
end

exit(RWS::CLI.main(ARGV)) if $PROGRAM_NAME == __FILE__
