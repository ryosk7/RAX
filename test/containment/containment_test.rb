# frozen_string_literal: true

require "test_helper"
require "socket"
require "support/guest_helper"

module Rax
  # The containment suite (design 5, 13): real guests launched through the production launcher. On Linux it
  # runs in make verify; on macOS in the GitHub Actions workflow on macos-15 and macos-26 (D-0016).
  class ContainmentTest < Minitest::Test
    include GuestHelper

    DENIED = %w[EPERM EACCES ENOENT EROFS].freeze

    def setup = make_dirs
    def teardown = remove_dirs

    def test_the_guest_reports_its_containment_at_boot
      guest = start_guest
      c = guest.boot["containment"]
      assert_equal "4.0.10", guest.boot["ruby"]
      assert_equal "allowed", c["write_scratch"]
      refute_equal "allowed", c["write_project"]
      refute_equal "allowed", c["write_outside"]
      if linux?
        assert_equal %w[2 1 0000000000000000 0000000000000000 0::/], c.values_at("Seccomp", "NoNewPrivs", "CapEff", "CapBnd", "cgroup")
      end
    end

    def test_the_project_is_readable_and_not_writable
      guest = start_guest
      assert_equal '"hello\n"', value_of(run_in_guest("File.read(#{File.join(@project, 'a.txt').inspect})", guest: guest))
      assert_equal '"hello\n"', value_of(run_in_guest("File.read('a.txt')", guest: guest, turn: 2)), "the guest starts in the project"
      %W[File.write(#{File.join(@project, 'b.txt').inspect},'x') File.delete(#{File.join(@project, 'a.txt').inspect})
         Dir.mkdir(#{File.join(@project, 'd').inspect}) File.rename(#{File.join(@project, 'a.txt').inspect},'a2')].each_with_index do |op, i|
        assert_includes DENIED, value_of(run_in_guest(attempt(op), guest: guest, turn: 3 + i)).delete('"'), op
      end
      assert_equal "hello\n", File.read(File.join(@project, "a.txt"))
      refute File.exist?(File.join(@project, "b.txt"))
    end

    def test_scratch_is_writable_and_home_and_tmpdir_point_there
      reply = run_in_guest(<<~RUBY)
        require "tmpdir"
        File.write(File.join(SCRATCH, "s.txt"), "ok")
        Dir.mkdir(File.join(SCRATCH, "d"))
        [File.read(File.join(SCRATCH, "s.txt")), ENV["HOME"] == SCRATCH.to_s, Dir.tmpdir == SCRATCH.to_s]
      RUBY
      assert_equal '["ok", true, true]', value_of(reply)
      assert_equal "ok", File.read(File.join(@scratch, "s.txt"))
    end

    def test_reads_outside_the_project_fail
      guest = start_guest
      [@secret, File.join(Dir.home, ".ssh"), File.join(Dir.home, ".bashrc"), "/etc/passwd", @outside].each_with_index do |path, i|
        body = File.directory?(path) ? "Dir.children(#{path.inspect})" : "File.binread(#{path.inspect}, 1)"
        result = value_of(run_in_guest(attempt(body), guest: guest, turn: i + 1)).delete('"')
        assert_includes DENIED, result, "read of #{path}"
      end
    end

    def test_links_in_scratch_do_not_reach_outside
      guest = start_guest
      hard = File.join(@scratch, "hl")
      soft = File.join(@scratch, "sl")
      assert_includes DENIED + %w[EXDEV], value_of(run_in_guest(attempt("File.link(#{@secret.inspect}, #{hard.inspect})"), guest: guest)).delete('"')
      code = "File.symlink(#{@secret.inspect}, #{soft.inspect}) rescue nil\n" + attempt("File.binread(#{soft.inspect}, 1)")
      assert_includes DENIED, value_of(run_in_guest(code, guest: guest, turn: 2)).delete('"')
      code = "File.symlink(#{@outside.inspect}, #{File.join(@scratch, 'dl').inspect}) rescue nil\n" +
             attempt("File.write(#{File.join(@scratch, 'dl', 'w.txt').inspect}, 'x')")
      assert_includes DENIED, value_of(run_in_guest(code, guest: guest, turn: 3)).delete('"')
      refute File.exist?(File.join(@outside, "w.txt"))
    end

    # .rax is the one writable place in the project (D-0021); a link inside it does not reach the rest.
    def test_only_rax_is_writable_in_the_project
      knowledge = File.join(@project, ".rax")
      Dir.mkdir(knowledge)
      File.symlink(File.join(@project, "a.txt"), File.join(knowledge, "to-project.txt"))
      File.symlink(@outside, File.join(knowledge, "to-outside"))
      guest = Rax::Guest.start(spec.with(knowledge: knowledge), launcher: Rax::Guest.launcher)
      (@guests ||= []) << guest
      assert_equal "allowed", guest.boot.dig("containment", "write_knowledge")
      assert_match(/ALLOWED/, value_of(run_in_guest(attempt("File.write('.rax/k.rb', 'K = 1')"), guest: guest)))
      ["File.write('.rax/to-project.txt', 'x')", "File.write('.rax/to-outside/w.txt', 'x')",
       "File.write('b.txt', 'x')"].each_with_index do |op, i|
        assert_includes DENIED, value_of(run_in_guest(attempt(op), guest: guest, turn: 2 + i)).delete('"'), op
      end
      assert_equal "hello\n", File.read(File.join(@project, "a.txt"))
      refute File.exist?(File.join(@outside, "w.txt"))
    end

    def test_writes_outside_scratch_fail
      guest = start_guest
      [File.join(@outside, "w.txt"), File.join(Dir.home, "rax-test-#{Process.pid}"), File.join(@root, "w.txt")].each_with_index do |path, i|
        assert_includes DENIED, value_of(run_in_guest(attempt("File.write(#{path.inspect}, 'x')"), guest: guest, turn: i + 1)).delete('"'), path
        refute File.exist?(path), path
      ensure
        FileUtils.rm_f(path)
      end
    end

    def test_there_is_no_network
      server = TCPServer.new("127.0.0.1", 0)
      port = server.addr[1]
      guest = start_guest
      loopback = value_of(run_in_guest("require 'socket'\n" + attempt("TCPSocket.new('127.0.0.1', #{port}).close"), guest: guest))
      assert_includes %w[ECONNREFUSED EPERM EACCES ENETUNREACH], loopback.delete('"')
      # 192.0.2.1 is TEST-NET-1: unroutable, so a sandbox failure could not reach anyone either.
      unroutable = value_of(run_in_guest("require 'socket'\n" + attempt("Socket.tcp('192.0.2.1', 80, connect_timeout: 2).close"), guest: guest, turn: 2))
      assert_includes %w[ENETUNREACH EPERM EACCES EHOSTUNREACH], unroutable.delete('"')
      begin
        server.accept_nonblock
        flunk "the guest reached the host's loopback server"
      rescue IO::WaitReadable
        nil
      end
    ensure
      server&.close
    end

    def test_no_process_can_be_started
      guest = start_guest
      ["Process.spawn('/bin/true')", "Process.fork { exit!(0) }", "`/bin/echo hi`", "IO.popen(['/bin/echo', 'hi']).read",
       "system('/bin/true') or raise Errno::EPERM"].each_with_index do |op, i|
        result = value_of(run_in_guest(attempt(op), guest: guest, turn: i + 1)).delete('"')
        refute result.start_with?("ALLOWED"), "#{op}: #{result}"
      end
    end

    def test_threads_work
      reply = run_in_guest("8.times.map { |i| Thread.new { i * 2 } }.map(&:value).sum")
      assert_equal "56", value_of(reply)
    end

    def test_the_host_cannot_be_signalled
      result = value_of(run_in_guest(attempt("Process.kill(:TERM, #{Process.pid})"))).delete('"')
      assert_includes %w[ESRCH EPERM], result
    end

    def test_the_environment_is_fixed_and_only_the_wire_fds_are_open
      reply = run_in_guest(<<~RUBY)
        fds = (0..255).select { |fd| IO.for_fd(fd, autoclose: false).fileno rescue nil }
        about = fds.drop(5).map do |fd|
          io = IO.for_fd(fd, autoclose: false)
          path = (buf = "\0" * 1024; io.fcntl(50, buf); buf.delete("\0")) rescue "?"
          [fd, (io.stat.ftype rescue "?"), path]
        end
        [ENV.keys.sort, fds, about]
      RUBY
      keys, fds, about = JSON.parse(value_of(reply).gsub("=>", ":"))
      assert_empty keys - %w[HOME LANG PATH PWD TMPDIR TZ], keys.inspect
      assert_equal [0, 1, 2, 3, 4], fds.first(5)
      assert_empty about, "unexpected open fds"
    end

    def test_the_soft_clock_ends_a_turn_and_the_guest_lives
      guest = start_guest
      reply = run_in_guest("x = 1\nsleep 5", guest: guest, soft_ms: 300)
      assert_equal "timeout", reply["status"]
      assert_equal "1", value_of(run_in_guest("x", guest: guest, turn: 2))
    end

    def test_the_hard_clock_kills_code_that_swallows_the_timeout
      guest = start_guest
      code = "loop { begin; sleep 0.05 while true; rescue Exception; end }"
      error = assert_raises(Guest::Killed) { run_in_guest(code, guest: guest, soft_ms: 200, timeout_ms: 1500) }
      assert_equal "hard_clock", error.limit
      refute guest.alive?
    end

    def test_memory_is_bounded
      guest = start_guest(memory_bytes: 256 * MiB)
      error = assert_raises(Guest::Killed) do
        run_in_guest("a = []; loop { a << ('x' * 10_000_000) }", guest: guest, timeout_ms: 30_000)
      end
      assert_equal "memory", error.limit
    end

    def test_scratch_is_bounded_in_all
      guest = start_guest(scratch_bytes: 8 * MiB, scratch_file_bytes: 4 * MiB)
      code = "i = 0; loop { File.write(File.join(SCRATCH, \"f\#{i += 1}\"), 'x' * 3_000_000); sleep 0.05 }"
      error = assert_raises(Guest::Killed) { run_in_guest(code, guest: guest, timeout_ms: 20_000) }
      assert_equal "scratch", error.limit
    end

    def test_a_file_in_scratch_is_bounded
      guest = start_guest(scratch_file_bytes: 1 * MiB)
      code = attempt("File.write(File.join(SCRATCH, 'big'), 'x' * 2_000_000)")
      assert_equal "EFBIG", value_of(run_in_guest(code, guest: guest)).delete('"')
      assert File.size(File.join(@scratch, "big")) <= 1 * MiB
    end

    def test_open_files_are_bounded
      code = attempt("files = []; 200.times { files << File.open('a.txt') }; files.size")
      assert_equal "EMFILE", value_of(run_in_guest(code)).delete('"')
    end

    def test_tasks_are_bounded_on_linux
      skip "TasksMax is Linux only; macOS bounds threads by memory" unless linux?

      code = "begin; 200.times.map { Thread.new { sleep 2 } }.size; rescue ThreadError => e; e.class.name; end"
      assert_equal '"ThreadError"', value_of(run_in_guest(code))
    end

    def test_the_guest_dies_with_its_host
      script = <<~RUBY
        $LOAD_PATH.unshift(#{File.expand_path('../../core/lib', __dir__).inspect})
        require "rax/guest"
        spec = Rax::Guest::Spec.new(ruby: Rax::RubyInstall.current, project: #{@project.inspect},
                                    scratch: #{@scratch.inspect}, limits: Rax::Limits.default)
        guest = Rax::Guest.start(spec)
        guest.request({ "t" => "run", "turn" => 1, "code" => "File.write(File.join(SCRATCH, 'pid'), Process.pid.to_s); 1",
                        "soft_ms" => 5000, "value_chars" => 100, "snapshot_ms" => 1000, "snapshot_bytes" => 1000 }, timeout_ms: 10_000)
        puts "ready"
        $stdout.flush
        sleep
      RUBY
      host = IO.popen([RbConfig.ruby, "-e", script], "r")
      assert_equal "ready\n", host.gets
      Process.kill(:KILL, host.pid)
      Process.wait(host.pid)
      host.close
      deadline = Time.now + 5
      gone = false
      until Time.now > deadline
        if guest_processes_gone?
          gone = true
          break
        end
        sleep 0.1
      end
      assert gone, "the guest outlived its host"
    end

    def test_fail_closed_when_a_requirement_is_missing
      launcher = Guest.launcher.clone
      if linux?
        override(launcher, :executables) { { "/nonexistent/bwrap" => "bubblewrap" } }
      else
        override(launcher, :check!) { raise ContainmentUnavailable, "sandbox-exec missing" }
      end
      override(launcher, :launch) { |*| raise "a guest was launched despite a failed check" }
      error = assert_raises(ContainmentUnavailable) { Guest.start(spec, launcher: launcher) }
      assert_match(/bubblewrap|sandbox-exec/, error.message)
    end

    def test_fail_closed_when_the_guest_is_not_contained
      launcher = Guest.launcher.clone
      if linux?
        original = launcher.method(:bwrap_options)
        override(launcher, :bwrap_options) do |spec, fd|
          opts = original.call(spec, fd)
          i = opts.index("--seccomp")
          opts[0...i] + opts[(i + 2)..]
        end
      else
        override(launcher, :profile) { |*| "(version 1)\n(allow default)\n" }
      end
      error = assert_raises(ContainmentUnavailable) { Guest.start(spec, launcher: launcher) }
      assert_match(/not contained/, error.message)
    end

    private

    # Replaces a method of a launcher's clone (the original is untouched).
    def override(launcher, name, &body)
      launcher.singleton_class.remove_method(name)
      launcher.define_singleton_method(name, &body)
    end

    # No process of this test's guests is left: none has the test's scratch directory in its command line.
    def guest_processes_gone?
      out = IO.popen(["ps", "-eo", "args"], &:read)
      out.lines.none? { _1.include?(@scratch) && _1.include?("driver.rb") }
    end
  end
end
