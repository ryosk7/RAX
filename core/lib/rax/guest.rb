# frozen_string_literal: true

require "json"
require "rax/limits"
require "rax/ruby_install"

module Rax
  # Containment cannot be set up, or the guest's self-report shows it is not in place (design 5.4). Nothing
  # runs; the message names what is missing and how to fix it.
  class ContainmentUnavailable < StandardError; end

  # One contained CRuby process and the wire to it (design 5, 6). The host side only: it spawns the guest
  # through the platform's launcher, sends frames on fd 3, reads frames on fd 4 and drains fd 1 and 2, and
  # kills the guest when it breaks a limit or the protocol. Nothing the guest sends is evaluated, loaded or
  # opened: frames are size-capped JSON whose fields are checked as data (design 11, T5).
  class Guest
    DRIVER = File.expand_path("../../guest/driver.rb", __dir__)
    MAX_FRAME = 64 * 1024 * 1024
    POLL = 0.05
    SCRATCH_POLL = 0.25

    # The guest broke a limit or the protocol and was killed. limit is one of: hard_clock, memory, scratch,
    # broken_frame, died.
    class Killed < StandardError
      attr_reader :limit

      def initialize(limit, detail = nil)
        @limit = limit
        super([limit, detail].compact.join(": "))
      end
    end

    # What one request produced besides the reply: the guest's output, as bytes, and how many bytes past the
    # per-turn cap were dropped.
    Output = Data.define(:stdout, :stderr, :dropped)

    # What the guest gets: the Ruby install, the project (read-only), scratch (read-write), the limits, the ISeq
    # cache directory (read-only) when there is one, and the project's knowledge directory .rax (read-write, D-0021)
    # when there is one.
    Spec = Data.define(:ruby, :project, :scratch, :limits, :iseq, :knowledge) do
      def initialize(ruby:, project:, scratch:, limits:, iseq: nil, knowledge: nil) = super
    end

    # What the driver requires at boot (design 6.1); the ISeq cache holds these and what they load.
    BOOT_LIBS = %w[json set date time pp stringio strscan digest pathname did_you_mean].freeze

    def self.launcher
      case RUBY_PLATFORM
      when /x86_64-linux/
        require "rax/guest/linux"
        Linux
      when /darwin/
        require "rax/guest/macos"
        Macos
      else
        raise ContainmentUnavailable, "RAX supports x86_64 Linux and macOS; this host is #{RUBY_PLATFORM}"
      end
    end

    # Starts a contained guest and waits for its boot frame. Raises ContainmentUnavailable when containment
    # cannot be set up or the guest's self-report is wrong, and Killed when it dies or does not boot in time.
    def self.start(spec, launcher: self.launcher, max_frame: MAX_FRAME)
      launcher.check!
      new(spec, launcher, max_frame: max_frame)
    end

    # Every guest is spawned by one thread that lives as long as the host. On Linux, bwrap's --die-with-parent
    # (PR_SET_PDEATHSIG) fires when the thread that spawned it exits, not the process, so a guest spawned by a
    # short-lived thread (the MCP server's warm-up) would be killed with it.
    SPAWN_QUEUE = Queue.new
    SPAWN_LOCK = Mutex.new

    def self.spawn_from_main_thread(*args, **opts)
      SPAWN_LOCK.synchronize do
        @spawner ||= Thread.new do
          loop do
            job, reply = SPAWN_QUEUE.pop
            reply.push(begin
              [:ok, Process.spawn(*job[0], **job[1])]
            rescue StandardError => e
              [:error, e]
            end)
          end
        end
      end
      reply = Queue.new
      SPAWN_QUEUE.push([[args, opts], reply])
      kind, value = reply.pop
      raise value if kind == :error

      value
    end

    attr_reader :boot, :pid

    def initialize(spec, launcher, max_frame: MAX_FRAME)
      @spec = spec
      @max_frame = max_frame
      @limits = spec.limits
      @launcher = launcher
      @buffer = +"".b
      @out = { stdout: +"".b, stderr: +"".b }
      @dropped = 0
      @dead = false
      spawn_guest
      @boot = read_reply(deadline: now + @limits.boot_ms / 1000.0)
      expect(@boot, "boot")
      problems = @launcher.verify_boot(@boot, @handle, spec)
      unless problems.empty?
        kill
        raise ContainmentUnavailable, "the guest is not contained: #{problems.join('; ')}"
      end
      take_output # the boot's own output is not a turn's
    rescue Killed
      kill
      raise
    end

    # Sends a frame and returns the guest's reply, a Hash. Raises Killed after killing the guest when the
    # deadline passes, a limit is broken, the reply is not a well-formed frame, or the guest dies.
    def request(frame, timeout_ms:)
      raise Killed.new("died", "the guest is gone") if @dead

      write_frame(frame)
      read_reply(deadline: now + timeout_ms / 1000.0)
    rescue Killed
      kill
      raise
    end

    # The output since the last call, then drained: everything the guest wrote before it sent its last reply
    # is already in the pipes (design 6.3).
    def take_output
      pump_output
      out = Output.new(stdout: @out[:stdout], stderr: @out[:stderr], dropped: @dropped)
      @out = { stdout: +"".b, stderr: +"".b }
      @dropped = 0
      out
    end

    def alive? = !@dead

    def kill
      return if @dead

      @dead = true
      @launcher.kill(@handle)
      begin
        Process.kill(:KILL, -@pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
      reap
      [@to_guest, @from_guest, @stdout, @stderr].each { _1.close unless _1.closed? }
      @launcher.cleanup(@handle)
    end

    # Why the guest died, once it has: memory when the platform says it ran out, otherwise died.
    def death_cause = @launcher.death_cause(@handle, @status)

    private

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def spawn_guest
      to_r, @to_guest = IO.pipe
      @from_guest, from_w = IO.pipe
      @stdout, out_w = IO.pipe
      @stderr, err_w = IO.pipe
      [@from_guest, @stdout, @stderr].each { _1.binmode }
      @to_guest.binmode
      @to_guest.sync = true
      launch = @launcher.launch(@spec, driver_args)
      @handle = launch.handle
      @pid = self.class.spawn_from_main_thread(
        launch.env, *launch.argv,
        unsetenv_others: true, pgroup: true, chdir: @spec.project, close_others: true, in: File::NULL, out: out_w, err: err_w, 3 => to_r, 4 => from_w,
        **launch.fds,
        rlimit_nofile: @limits.nofile, rlimit_core: 0, rlimit_fsize: @limits.scratch_file_bytes,
      )
      @launcher.started(@handle, @pid)
    ensure
      [to_r, from_w, out_w, err_w].each { _1&.close }
      launch&.fds&.each_value(&:close)
    end

    # The driver's command line, without the interpreter: the launcher maps host paths to the guest's view.
    def driver_args
      ["--disable-gems", "--disable=error_highlight", *@spec.ruby.gem_paths.flat_map { ["-I", _1] }, DRIVER,
       @spec.project, @spec.scratch, @spec.iseq || "-", @spec.knowledge || "-"]
    end

    def write_frame(frame)
      @to_guest.write(JSON.generate(frame) + "\n")
    rescue Errno::EPIPE, IOError
      raise Killed.new(death_cause_after_exit, "the guest closed its input")
    end

    def expect(frame, type)
      raise Killed.new("broken_frame", "expected #{type}") unless frame["t"] == type
    end

    # Reads one frame from fd 4 while draining fd 1 and 2 and watching the limits.
    def read_reply(deadline:)
      next_scratch = now
      loop do
        if (line = take_line)
          return parse_frame(line)
        end

        raise Killed.new("hard_clock", "the turn passed its hard time limit") if now > deadline

        if now >= next_scratch
          used = scratch_bytes(@spec.scratch) + (@spec.knowledge ? scratch_bytes(@spec.knowledge) : 0)
          raise Killed.new("scratch", "scratch holds #{used} bytes") if used > @limits.scratch_bytes

          next_scratch = now + SCRATCH_POLL
        end
        if (limit = @launcher.over_limit(@handle, @pid, @limits))
          raise Killed.new(limit)
        end

        ready = IO.select([@from_guest, @stdout, @stderr], nil, nil, POLL)
        next unless ready

        ready[0].each do |io|
          if io.equal?(@from_guest)
            read_frame_bytes
          else
            pump(io)
          end
        end
      end
    end

    def take_line
      i = @buffer.byteindex("\n")
      return nil unless i

      raise Killed.new("broken_frame", "a frame passed #{@max_frame} bytes") if i > @max_frame

      line = @buffer.byteslice(0, i)
      @buffer = @buffer.byteslice(i + 1, @buffer.bytesize - i - 1)
      line
    end

    def read_frame_bytes
      @buffer << @from_guest.read_nonblock(1 << 20)
      raise Killed.new("broken_frame", "a frame passed #{@max_frame} bytes") if @buffer.bytesize > @max_frame + 1
    rescue IO::WaitReadable
      nil
    rescue EOFError
      raise Killed.new(death_cause_after_exit, "the guest exited")
    end

    def death_cause_after_exit
      reap(wait: 1.0)
      @launcher.death_cause(@handle, @status)
    end

    def reap(wait: 2.0)
      return @status if @status

      limit = now + wait
      loop do
        _, @status = Process.waitpid2(@pid, Process::WNOHANG)
        return @status if @status
        break if now > limit

        sleep 0.01
      end
      nil
    rescue Errno::ECHILD
      nil
    end

    # Each frame is one JSON object of at most MAX_FRAME bytes, with a string "t". Anything else is a broken
    # driver (design 6.2).
    def parse_frame(line)
      line = line.dup.force_encoding(Encoding::UTF_8)
      raise Killed.new("broken_frame", "a frame is not valid UTF-8") unless line.valid_encoding?

      frame = JSON.parse(line, max_nesting: 64, create_additions: false, allow_nan: false)
      raise Killed.new("broken_frame", "a frame is not an object") unless frame.is_a?(Hash) && frame["t"].is_a?(String)

      frame
    rescue JSON::ParserError, JSON::NestingError
      raise Killed.new("broken_frame", "a frame is not JSON")
    end

    def pump_output
      return if @stdout.closed?

      pump(@stdout)
      pump(@stderr)
    end

    def pump(io)
      key = io.equal?(@stdout) ? :stdout : :stderr
      loop do
        chunk = io.read_nonblock(1 << 16)
        room = @limits.output_bytes - @out[key].bytesize
        @out[key] << chunk.byteslice(0, [room, 0].max) if room.positive?
        @dropped += [chunk.bytesize - [room, 0].max, 0].max
      end
    rescue IO::WaitReadable, EOFError, IOError
      nil
    end

    # Bytes of the regular files under scratch, found with lstat: links are never followed (design 11, T7).
    def scratch_bytes(dir)
      total = 0
      stack = [dir]
      until stack.empty?
        d = stack.pop
        begin
          Dir.each_child(d) do |name|
            path = File.join(d, name)
            st = File.lstat(path)
            if st.directory? then stack << path
            elsif st.file? then total += st.size
            end
          end
        rescue SystemCallError
          next
        end
      end
      total
    end
  end
end
