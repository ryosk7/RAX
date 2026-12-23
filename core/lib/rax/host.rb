# frozen_string_literal: true

require "digest"
require "json"
require "socket"
require "rax/session"

module Rax
  class HostUnavailable < StandardError; end

  # The process that owns a project's Ruby session (D-0026). Every entry reaches the same live session through
  # it, over a Unix socket: `rax ruby` from any agent's shell, undo and reset. There is one per
  # project, because it holds the project's lock. It exits after idle_s without a request; the session's image
  # keeps what it held for the next one. The box is the boundary whichever entry the code came through.
  class Host
    IDLE_S = 1800
    MAX_REQUEST = 8 << 20

    # The socket's directory: short enough for sun_path on every platform (104 bytes on macOS), the same for every
    # client whatever its TMPDIR, and one only this user can enter.
    def self.socket_dir
      dir = "/tmp/rax-#{Process.uid}"
      begin
        Dir.mkdir(dir, 0o700)
      rescue Errno::EEXIST
        nil
      end
      st = File.lstat(dir)
      unless st.directory? && st.uid == Process.uid && (st.mode & 0o077).zero?
        raise HostUnavailable, "#{dir} must be a directory that only this user owns and can enter"
      end

      dir
    end

    def self.socket_path(home, project)
      File.join(socket_dir, "#{Digest::SHA256.hexdigest("#{home}\0#{project}")[0, 24]}.sock")
    end

    # Serves the project's session until it is idle. Returns at once when another host owns the project: its
    # clients reach that one.
    def self.serve(project:, home: Store.home, idle_s: IDLE_S)
      Guest.stdio
      session = Session.new(project: project, home: home)
      return 0 if session.ephemeral?

      path = socket_path(home, project)
      File.unlink(path) if File.symlink?(path) || File.exist?(path) # left by a host that died: the lock is ours
      server = UNIXServer.new(path)
      new(session, server, path, idle_s).run
      0
    ensure
      session&.close
    end

    def initialize(session, server, path, idle_s)
      @session = session
      @server = server
      @path = path
      @idle_s = idle_s
      @lock = Mutex.new
      @active = 0
      @last = now
      @stop_r, @stop_w = IO.pipe
    end

    def run
      loop do
        ready, = IO.select([@server, @stop_r], nil, nil, [@idle_s, 5].min)
        break if ready&.include?(@stop_r)

        if ready
          client = @server.accept
          @lock.synchronize { @active += 1 }
          Thread.new(client) { |c| serve_client(c) }
        elsif idle?
          break
        end
      end
    ensure
      File.unlink(@path) if File.exist?(@path)
      @server.close
    end

    private

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def idle? = @lock.synchronize { @active.zero? && now - @last > @idle_s }

    def serve_client(client)
      line = client.gets("\n", MAX_REQUEST)
      reply = line ? answer(line) : nil
      client.write(JSON.generate(reply) + "\n") if reply
    rescue SystemCallError, IOError
      nil # the client went away; the turn, if any, is journaled all the same
    ensure
      client.close
      @lock.synchronize do
        @active -= 1
        @last = now
      end
    end

    def answer(line)
      request = JSON.parse(line)
      return reply("a request is a JSON object", true) unless request.is_a?(Hash)

      case request["op"]
      when "run"
        timeout = request["timeout_s"]
        { "result" => @session.run(request["code"].to_s, timeout_s: timeout.is_a?(Integer) ? timeout : nil).to_json_object }
      when "undo" then result(@session.undo)
      when "reset" then result(@session.reset)
      when "stop"
        @stop_w.write(".")
        reply("", false)
      when "warm"
        @session.warm_up
        reply("", false)
      else reply("unknown request #{request['op'].to_s[0, 40]}", true)
      end
    rescue JSON::ParserError
      reply("a request is one line of JSON", true)
    rescue ContainmentUnavailable, JournalFailure, JournalCorrupt, ArgumentError => e
      reply("rax cannot run Ruby here: #{e.message}", true)
    end

    def result(r) = reply(r.text, r.error)
    def reply(text, error) = { "text" => text, "error" => error }
  end
end
