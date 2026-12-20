# frozen_string_literal: true

require "json"
require "rax/limits"
require "rax/ruby_install"

module Rax
  # The guest cannot run: this Ruby has no restricted Ruby::Box, or the box refuses to start. Nothing runs; the
  # message names what is missing and how to fix it.
  class ContainmentUnavailable < StandardError; end

  # The project's code in a restricted Ruby::Box of this process (rax-next 4, 5). The host side: it makes the box,
  # evaluates the driver in it, and talks to the driver only in JSON strings. The box is the boundary: its file,
  # process, network and loading gates are in CRuby (box/README.md); the host stops the box when a turn passes its
  # hard limit. Nothing the driver returns is evaluated or opened: replies are size-capped JSON whose fields are
  # checked as data (design 11, T5).
  class Guest
    DRIVER = File.expand_path("../../guest/driver.rb", __dir__)
    CODE = File.expand_path("../../guest/code.rb", __dir__)
    MAX_FRAME = 64 * 1024 * 1024

    # The guest broke a limit or the protocol and was stopped. limit is one of: hard_clock, cpu, memory,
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

    # What the guest gets: the Ruby install, the project (read and write, except .git/), the limits, the
    # directory where the box journals its writes, and the project's knowledge directory .rax (D-0021).
    Spec = Data.define(:ruby, :project, :limits, :journal, :knowledge) do
      def initialize(ruby:, project:, limits:, journal:, knowledge: nil) = super
    end

    # What the driver requires at boot (design 6.1).
    BOOT_LIBS = %w[json set date time pp stringio strscan digest pathname did_you_mean].freeze

    # Raises ContainmentUnavailable unless this process can make a restricted box.
    def self.check!
      unless defined?(::Ruby::Box) && ::Ruby::Box.respond_to?(:enabled?) && ::Ruby::Box.enabled?
        raise ContainmentUnavailable, "Ruby::Box is off in this process; run rax with RUBY_BOX=1 (bin/rax does)"
      end
      return if ::Ruby::Box.method_defined?(:stop) && ::Ruby::Box.const_defined?(:Stopped, false)

      raise ContainmentUnavailable, "#{RbConfig.ruby} has no restricted Ruby::Box; build the box Ruby with box/build-ruby " \
                                    "and point RAX_RUBY at it"
    end

    def self.start(spec, max_frame: MAX_FRAME)
      check!
      new(spec, max_frame: max_frame)
    end

    # The box's code reads fd 0 and writes fd 1 and 2 like any Ruby code. fd 0 becomes /dev/null and fd 1 and 2
    # pipes this process drains, so the box never reads or writes the host's own stdio and what it
    # prints is kept for the turn. The main box's $stdin, $stdout and $stderr move to copies of the original
    # descriptors. Done once, before the first box.
    STDIO_LOCK = Mutex.new

    def self.stdio
      STDIO_LOCK.synchronize do
        @stdio ||= begin
          host_in = STDIN.dup
          host_out = STDOUT.dup
          host_err = STDERR.dup
          host_out.sync = true
          host_err.sync = true
          pipes = { stdout: IO.pipe, stderr: IO.pipe }
          STDIN.reopen(File::NULL)
          STDOUT.reopen(pipes[:stdout][1])
          STDERR.reopen(pipes[:stderr][1])
          pipes.each_value { |r, w| w.close; r.binmode }
          STDOUT.sync = true
          STDERR.sync = true
          $stdin = host_in
          $stdout = host_out
          $stderr = host_err
          sink = Sink.new
          pipes.each do |key, (r, _)|
            sink.add(key, r)
            Thread.new { sink.drain(r) }
          end
          { in: host_in, out: host_out, err: host_err, sink: sink }
        end
      end
    end

    # Collects what the box writes to fd 1 and 2, up to a cap per stream; the rest is counted. A thread per pipe
    # reads as the box writes, so a box that prints much never blocks; take reads what is left, so a turn's output
    # is whole when its call returns.
    class Sink
      def initialize
        @lock = Mutex.new
        @cap = Limits::DEFAULTS.fetch(:output_bytes)
        @pipes = {}
        clear
      end

      def cap=(bytes)
        @lock.synchronize { @cap = bytes }
      end

      def add(key, io)
        @lock.synchronize { @pipes[key] = io }
      end

      def drain(io)
        key = @lock.synchronize { @pipes.key(io) }
        loop do
          io.wait_readable
          @lock.synchronize { read_available(key, io) }
        end
      rescue EOFError, IOError
        nil
      end

      def take
        @lock.synchronize do
          @pipes.each { |key, io| read_available(key, io) }
          out = Output.new(stdout: @out[:stdout], stderr: @out[:stderr], dropped: @dropped)
          clear
          out
        end
      end

      private

      def read_available(key, io)
        loop do
          chunk = io.read_nonblock(1 << 16, exception: false)
          break if chunk == :wait_readable || chunk.nil?

          room = @cap - @out[key].bytesize
          @out[key] << chunk.byteslice(0, [room, 0].max) if room.positive?
          @dropped += [chunk.bytesize - [room, 0].max, 0].max
        end
      end

      def clear
        @out = { stdout: +"".b, stderr: +"".b }
        @dropped = 0
      end
    end

    attr_reader :boot

    def initialize(spec, max_frame: MAX_FRAME)
      @spec = spec
      @limits = spec.limits
      @max_frame = max_frame
      @sink = self.class.stdio[:sink]
      @sink.cap = @limits.output_bytes
      @box = ::Ruby::Box.new(project: spec.project, cpu_seconds: @limits.hard_ms / 1000.0,
                             memory_bytes: @limits.memory_bytes, journal: spec.journal)
      @dead = false
      deadline_ms = @limits.boot_ms
      call_box(File.read(DRIVER), deadline_ms, string: false)
      call_box(File.read(CODE), deadline_ms, string: false) # the Code queries, before the boot marks the baseline
      @boot = parse_frame(call_box("Rax::Driver.boot(#{spec.project.dump})", deadline_ms))
      expect(@boot, "boot")
      take_output # the boot's own output is not a turn's
    rescue ::Ruby::Box::Stopped, SecurityError, ScriptError, StandardError => e
      raise if e.is_a?(Killed)

      kill
      raise ContainmentUnavailable, "the box did not start: #{e.class}: #{e.message}"
    end

    # Sends a frame and returns the driver's reply, a Hash. Raises Killed after stopping the box when the deadline
    # passes, a budget is used up, the reply is not a well-formed frame, or the driver fails.
    def request(frame, timeout_ms:)
      raise Killed.new("died", "the guest is gone") if @dead

      parse_frame(call_box("Rax::Driver.handle(#{JSON.generate(frame).dump})", timeout_ms))
    rescue Killed
      kill
      raise
    end

    # The output since the last call, then drained.
    def take_output = @sink.take

    def alive? = !@dead

    def kill
      return if @dead

      @dead = true
      @box&.stop
      @box = nil
    end

    private

    # Evaluates code in the box with a hard wall clock: past it, the box is stopped (B5), which ends every thread
    # and ractor of the box without running its rescue or ensure clauses.
    def call_box(code, timeout_ms, string: true)
      box = @box
      expired = false
      watchdog = Thread.new do
        sleep(timeout_ms / 1000.0)
        expired = true
        box.stop
      end
      result = box.eval(code)
      raise Killed.new("broken_frame", "the driver returned #{result.class}") if string && !result.is_a?(String)

      result
    rescue ::Ruby::Box::Stopped => e
      limit = if expired then "hard_clock"
              elsif e.message.include?("allocation") then "memory"
              else "cpu"
              end
      raise Killed.new(limit, e.message)
    rescue Killed
      raise
    rescue Exception => e # rubocop:disable Lint/RescueException
      raise Killed.new("died", "the driver raised #{e.class}: #{e.message[0, 500]}")
    ensure
      watchdog&.kill
      watchdog&.join
    end

    def expect(frame, type)
      raise Killed.new("broken_frame", "expected #{type}") unless frame["t"] == type
    end

    # Each reply is one JSON object of at most max_frame bytes, with a string "t". Anything else is a broken
    # driver (design 6.2).
    def parse_frame(line)
      raise Killed.new("broken_frame", "a frame passed #{@max_frame} bytes") if line.bytesize > @max_frame

      line = line.b.force_encoding(Encoding::UTF_8)
      raise Killed.new("broken_frame", "a frame is not valid UTF-8") unless line.valid_encoding?

      frame = JSON.parse(line, max_nesting: 64, create_additions: false, allow_nan: false)
      raise Killed.new("broken_frame", "a frame is not an object") unless frame.is_a?(Hash) && frame["t"].is_a?(String)

      frame
    rescue JSON::ParserError, JSON::NestingError
      raise Killed.new("broken_frame", "a frame is not JSON")
    end
  end
end
