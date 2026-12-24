# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require "socket"
require "rws/host"

module RWS
  # An entry's handle on the project's session (D-0026): it sends one request at a time to the project's host and
  # starts the host when none is listening. It answers like a Session.
  class Client
    START_WAIT_S = 30
    CLI = File.expand_path("cli.rb", __dir__)
    LIB = File.expand_path("..", __dir__)

    def initialize(project:, home: Store.home, env: {})
      @project = project
      @home = home
      @env = env
      @path = Host.socket_path(home, project)
    end

    def ephemeral? = false
    # A Result, as Session#run returns it. A host that could not run the request answers with a message.
    def run(code, timeout_s: nil)
      reply = call({ "op" => "run", "code" => code.to_s, "timeout_s" => timeout_s }.compact)
      return Result.from_json_object(reply["result"]) if reply["result"].is_a?(Hash)

      Result.new(status: "unavailable", message: reply["text"].to_s)
    end

    def undo = message(call("op" => "undo"))
    def reset = message(call("op" => "reset"))

    def warm_up
      call("op" => "warm")
      nil
    end

    def close = nil

    # Asks the project's host, if one is running, to close the session and exit, and waits until it has. True when
    # one was running.
    def stop(wait_s: 10)
      socket = UNIXSocket.new(@path)
      socket.write(JSON.generate("op" => "stop") + "\n")
      socket.gets
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait_s
      sleep 0.02 while File.exist?(@path) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      true
    rescue Errno::ENOENT, Errno::ECONNREFUSED
      false
    ensure
      socket&.close
    end

    private

    def message(reply) = Session::Reply.new(text: reply["text"].to_s, error: reply["error"] == true)

    def call(request)
      socket = connect
      socket.write(JSON.generate(request) + "\n")
      line = socket.gets or raise HostUnavailable, "the project's host closed the connection without a reply"
      reply = JSON.parse(line)
      reply.is_a?(Hash) ? reply : {}
    ensure
      socket&.close
    end

    SANDBOX_HINT = "if a sandbox runs this command, let it run outside that sandbox: the box is the boundary"

    # Connects, starting the host first when none is listening. A host that is starting, or one another client
    # started at the same moment, is waited for. A host that exits without listening has failed, or left the project
    # to a host that is listening by now: after a moment, its log says which.
    def connect
      UNIXSocket.new(@path)
    rescue Errno::EPERM, Errno::EACCES => e
      raise HostUnavailable, "cannot reach the project's host (#{e.message}): #{SANDBOX_HINT}"
    rescue Errno::ENOENT, Errno::ECONNREFUSED
      host = start_host
      deadline = now + START_WAIT_S
      begin
        UNIXSocket.new(@path)
      rescue Errno::ENOENT, Errno::ECONNREFUSED
        deadline = [deadline, now + 1].min unless host.alive?
        raise HostUnavailable, "the project's host did not start: #{host_log_tail}; #{SANDBOX_HINT}" if now > deadline

        sleep 0.05
        retry
      end
    end

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def start_host
      FileUtils.mkdir_p(@home, mode: 0o700) # another entry may be starting the host at the same moment
      log = File.open(log_path, File::WRONLY | File::APPEND | File::CREAT, 0o600)
      env = { "RUBY_BOX" => "1", "RWS_HOME" => @home }.merge(@env)
      pid = Process.spawn(env, RbConfig.ruby, "-W:no-experimental", "-E", "UTF-8", "-I", LIB, CLI, "host", @project,
                          in: File::NULL, out: log, err: log, pgroup: true, chdir: @project)
      Process.detach(pid)
    rescue SystemCallError => e
      raise HostUnavailable, "cannot start the project's host (#{e.message}): #{SANDBOX_HINT}"
    ensure
      log&.close
    end

    def log_path = File.join(@home, "host.log")

    def host_log_tail
      File.readlines(log_path).last(1).join.strip[0, 300].then { _1.empty? ? "see #{log_path}" : _1 }
    rescue SystemCallError
      "see #{log_path}"
    end
  end
end
