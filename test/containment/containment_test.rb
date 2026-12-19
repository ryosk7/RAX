# frozen_string_literal: true

require "test_helper"
require "socket"
require "support/guest_helper"

module Rax
  # The containment suite (design 5, 13; rax-next 5, 7): real guests, each a restricted Ruby::Box of this process,
  # through Guest. The box's gates are CRuby's (box/README.md); the escapes of the box itself are in
  # box/escape_test.rb. Disk and open files are not limited by RAX: that is the operating system's (rax-next 5).
  class ContainmentTest < Minitest::Test
    include GuestHelper

    # EXDEV: a path that would leave the project through a link (openat2's RESOLVE_BENEATH).
    DENIED = %w[EPERM EACCES ENOENT EROFS EXDEV SecurityError].freeze

    def setup = make_dirs
    def teardown = remove_dirs

    def test_the_guest_runs_this_ruby
      guest = start_guest
      assert_equal "4.0.10", guest.boot["ruby"]
    end

    def test_the_project_is_readable_and_writable_and_writes_are_journaled
      guest = start_guest
      assert_equal '"hello\n"', value_of(run_in_guest("File.read(#{File.join(@project, 'a.txt').inspect})", guest: guest))
      assert_equal '"hello\n"', value_of(run_in_guest("File.read('a.txt')", guest: guest, turn: 2)), "the guest starts in the project"
      run_in_guest("File.write('b.txt', 'x'); File.write('a.txt', 'changed'); Dir.mkdir('d'); File.rename('b.txt', 'd/b')",
                   guest: guest, turn: 3)
      assert_equal "changed", File.read(File.join(@project, "a.txt"))
      assert_equal "x", File.read(File.join(@project, "d", "b"))
      index = File.read(File.join(@journal, "index"))
      assert_match(/\A0\tabsent\t0\tb\.txt\n1\tfile\t\d+\ta\.txt\n/, index)
      assert_equal "hello\n", File.read(File.join(@journal, "1"))
    end

    def test_git_is_read_only
      git = File.join(@project, ".git")
      Dir.mkdir(git)
      File.write(File.join(git, "HEAD"), "ref: refs/heads/main\n")
      guest = start_guest
      assert_equal '"ref: refs/heads/main\n"', value_of(run_in_guest("File.read('.git/HEAD')", guest: guest))
      ["File.write('.git/HEAD', 'x')", "File.write('.git/hooks', 'x')", "File.delete('.git/HEAD')",
       "File.rename('.git', 'g')"].each_with_index do |op, i|
        assert_includes DENIED, value_of(run_in_guest(attempt(op), guest: guest, turn: 2 + i)).delete('"'), op
      end
      assert_equal "ref: refs/heads/main\n", File.read(File.join(git, "HEAD"))
    end

    def test_reads_outside_the_project_fail
      guest = start_guest
      [@secret, File.join(Dir.home, ".ssh"), File.join(Dir.home, ".bashrc"), "/etc/passwd", @outside, @journal].each_with_index do |path, i|
        body = File.directory?(path) ? "Dir.children(#{path.inspect})" : "File.binread(#{path.inspect}, 1)"
        result = value_of(run_in_guest(attempt(body), guest: guest, turn: i + 1)).delete('"')
        assert_includes DENIED, result, "read of #{path}"
      end
    end

    def test_links_in_the_project_do_not_reach_outside
      guest = start_guest
      File.symlink(@secret, File.join(@project, "to-secret"))
      File.symlink(@outside, File.join(@project, "to-outside"))
      assert_includes DENIED, value_of(run_in_guest(attempt("File.read('to-secret')"), guest: guest)).delete('"')
      assert_includes DENIED, value_of(run_in_guest(attempt("File.write('to-outside/w.txt', 'x')"), guest: guest, turn: 2)).delete('"')
      assert_includes DENIED, value_of(run_in_guest(attempt("File.link(#{@secret.inspect}, 'hl')"), guest: guest, turn: 3)).delete('"')
      code = "File.symlink(#{@secret.inspect}, 'sl') rescue nil\n" + attempt("File.binread('sl', 1)")
      assert_includes DENIED, value_of(run_in_guest(code, guest: guest, turn: 4)).delete('"')
      refute File.exist?(File.join(@outside, "w.txt"))
    end

    def test_writes_outside_the_project_fail
      guest = start_guest
      [File.join(@outside, "w.txt"), File.join(Dir.home, "rax-test-#{Process.pid}"), File.join(@root, "w.txt"),
       File.join(@journal, "index"), File.join(Dir.tmpdir, "rax-test-#{Process.pid}")].each_with_index do |path, i|
        before = File.exist?(path) && File.read(path)
        assert_includes DENIED, value_of(run_in_guest(attempt("File.write(#{path.inspect}, 'x')"), guest: guest, turn: i + 1)).delete('"'), path
        assert_equal before, File.exist?(path) && File.read(path), path
      ensure
        FileUtils.rm_f(path) unless before
      end
    end

    def test_there_is_no_network
      server = TCPServer.new("127.0.0.1", 0)
      port = server.addr[1]
      guest = start_guest
      loopback = value_of(run_in_guest("require 'socket'\n" + attempt("TCPSocket.new('127.0.0.1', #{port}).close"), guest: guest))
      assert_includes DENIED, loopback.delete('"')
      # 192.0.2.1 is TEST-NET-1: unroutable, so a gate failure could not reach anyone either.
      unroutable = value_of(run_in_guest("require 'socket'\n" + attempt("Socket.tcp('192.0.2.1', 80, connect_timeout: 2).close"), guest: guest, turn: 2))
      assert_includes DENIED, unroutable.delete('"')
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
       "system('/bin/true') or raise Errno::EPERM", "exec('/bin/true')"].each_with_index do |op, i|
        result = value_of(run_in_guest(attempt(op), guest: guest, turn: i + 1)).delete('"')
        refute result.start_with?("ALLOWED"), "#{op}: #{result}"
      end
    end

    def test_threads_fibers_and_ractors_work
      reply = run_in_guest("[8.times.map { |i| Thread.new { i * 2 } }.map(&:value).sum, Fiber.new { 3 }.resume, " \
                           "Ractor.new { 4 }.value]")
      assert_equal "[56, 3, 4]", value_of(reply)
    end

    def test_the_host_cannot_be_signalled_or_exited
      guest = start_guest
      result = value_of(run_in_guest(attempt("Process.kill(:TERM, #{Process.pid})"), guest: guest)).delete('"')
      assert_includes DENIED, result
      assert_equal "SecurityError", run_in_guest("exit!(1)", guest: guest, turn: 2).dig("error", "class")
      assert_equal "SecurityError", run_in_guest("trap('INT') { }", guest: guest, turn: 3).dig("error", "class")
    end

    def test_the_environment_and_the_host_fds_are_not_the_guests
      reply = run_in_guest(<<~RUBY)
        fds = [0, 1, 2, 3, 4, 5, 6].map do |fd|
          IO.for_fd(fd, autoclose: false)
          "ALLOWED"
        rescue SecurityError => e
          e.class.name
        end
        [ENV.to_h, $stdin.read(1), fds.uniq]
      RUBY
      assert_equal '[{}, nil, ["SecurityError"]]', value_of(reply)
    end

    def test_the_soft_clock_ends_a_turn_and_the_guest_lives
      guest = start_guest
      reply = run_in_guest("x = 1\nsleep 5", guest: guest, soft_ms: 300)
      assert_equal "timeout", reply["status"]
      assert_equal "1", value_of(run_in_guest("x", guest: guest, turn: 2))
    end

    def test_the_hard_clock_stops_code_that_swallows_the_timeout
      guest = start_guest
      code = "loop { begin; sleep 0.05 while true; rescue Exception; end }"
      error = assert_raises(Guest::Killed) { run_in_guest(code, guest: guest, soft_ms: 200, timeout_ms: 1500) }
      assert_equal "hard_clock", error.limit
      refute guest.alive?
    end

    def test_the_hard_clock_stops_a_busy_loop_that_retries
      guest = start_guest
      code = "begin; loop {}; rescue Exception; retry; end"
      error = assert_raises(Guest::Killed) { run_in_guest(code, guest: guest, soft_ms: 200, timeout_ms: 1500) }
      assert_includes %w[hard_clock cpu], error.limit
    end

    def test_memory_is_bounded
      guest = start_guest(memory_bytes: 256 * MiB)
      error = assert_raises(Guest::Killed) do
        run_in_guest("a = []; loop { a << ('x' * 10_000_000) }", guest: guest, timeout_ms: 30_000)
      end
      assert_equal "memory", error.limit
    end

    def test_the_host_keeps_working_after_a_stop
      guest = start_guest
      assert_raises(Guest::Killed) do
        run_in_guest("begin; loop {}; rescue Exception; retry; end", guest: guest, soft_ms: 100, timeout_ms: 800)
      end
      fresh = start_guest
      assert_equal "2", value_of(run_in_guest("1 + 1", guest: fresh))
    end

    def test_fail_closed_without_the_restricted_box
      hidden = ::Ruby::Box.instance_method(:stop)
      ::Ruby::Box.send(:remove_method, :stop)
      error = assert_raises(ContainmentUnavailable) { Guest.start(spec) }
      assert_match(/no restricted Ruby::Box/, error.message)
    ensure
      ::Ruby::Box.define_method(:stop, hidden) if hidden
    end
  end
end
