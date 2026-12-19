# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require "socket"
require "rax/host"

module Rax
  # An entry's handle on the project's session (D-0026): it sends one request at a time to the project's host and
  # starts the host when none is listening. It answers like a Session, so the MCP server and the CLI use either.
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
    def run(code, timeout_s: nil) = call({ "op" => "run", "code" => code.to_s, "timeout_s" => timeout_s }.compact)
    def undo = call("op" => "undo")
    def reset = call("op" => "reset")

    def warm_up
      call("op" => "warm")
      nil
    end

    def close = nil

    # Asks the project's host, if one is running, to close the session and exit, and waits until it has.
    def stop(wait_s: 10)
      socket = UNIXSocket.new(@path)
      socket.write(JSON.generate("op" => "stop") + "\n")
      socket.gets
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait_s
      sleep 0.02 while File.exist?(@path) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      nil
    rescue Errno::ENOENT, Errno::ECONNREFUSED
      nil
    ensure
      socket&.close
    end

    private

    def call(request)
      socket = connect
      socket.write(JSON.generate(request) + "\n")
      line = socket.gets or raise HostUnavailable, "the project's host closed the connection without a reply"
      reply = JSON.parse(line)
      Session::Reply.new(text: reply["text"].to_s, error: reply["error"] == true)
    ensure
      socket&.close
    end

    # Connects, starting the host first when none is listening. A host that is starting, or one another client
    # started at the same moment, is waited for.
    def connect
      UNIXSocket.new(@path)
    rescue Errno::EPERM, Errno::EACCES => e
      raise HostUnavailable, "cannot reach the project's host (#{e.message}): an agent's sandbox is in the way; " \
                             "let `rax ruby` run outside it (for Codex: rax setup codex)"
    rescue Errno::ENOENT, Errno::ECONNREFUSED
      start_host
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + START_WAIT_S
      begin
        UNIXSocket.new(@path)
      rescue Errno::ENOENT, Errno::ECONNREFUSED
        raise HostUnavailable, "the project's host did not start; see #{File.join(@home, 'host.log')}" if
          Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
        retry
      end
    end

    def start_host
      FileUtils.mkdir_p(@home, mode: 0o700) # another entry may be starting the host at the same moment
      log = File.open(File.join(@home, "host.log"), File::WRONLY | File::APPEND | File::CREAT, 0o600)
      env = { "RUBY_BOX" => "1", "RAX_HOME" => @home }.merge(@env)
      pid = Process.spawn(env, RbConfig.ruby, "-W:no-experimental", "-E", "UTF-8", "-I", LIB, CLI, "host", @project,
                          in: File::NULL, out: log, err: log, pgroup: true, chdir: @project)
      Process.detach(pid)
    ensure
      log&.close
    end
  end
end
