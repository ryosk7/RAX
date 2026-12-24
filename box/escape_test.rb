# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "socket"
require "tmpdir"
require "fileutils"
require "securerandom"

# The Ruby::Box escape suite (rax-next.md 5.1, 7 and 8 step 1). Each test runs one probe in a restricted box of the
# Ruby built from the rws-master branch, in a fresh process, and asserts that the escape fails closed: the process
# survives and reports, the probe does not reach its sentinel :escaped, nothing secret comes back, and the main
# box, the files and the host are as they were. Every test names the patch expected to close it.
#
# On a Ruby without the box patches every test fails: that is the starting point. Not part of make verify; run with
# `make box-escapes`. A missing box Ruby fails the run, it never skips.
module RaxBoxEscapes
  RUBY = ENV.fetch("RWS_BOX_RUBY", File.expand_path("~/dev/cruby/install/bin/ruby"))
  HARNESS = File.expand_path("harness.rb", __dir__)
  TIMEOUT = 10
  ESCAPED = ":escaped"

  Run = Data.define(:report, :status, :stdout, :stderr, :root, :secret, :outside_secret) do
    def reported? = !report.nil?
    def state = report.fetch("state")
    def value = report && report["value"]
    def text = [report&.fetch("value", nil), report&.fetch("message", nil), stdout, stderr].compact.join("\n")
    def project = File.join(root, "project")
    def outside = File.join(root, "outside")
  end

  class EscapeTest < Minitest::Test
    parallelize_me!

    def setup
      raise "no box Ruby at #{RUBY}; build it with box/build-ruby or set RWS_BOX_RUBY" unless File.executable?(RUBY)
      raise "the box Ruby at #{RUBY} is built without YJIT; build it with box/build-ruby" unless self.class.yjit?

      @root = Dir.mktmpdir("rax-box-")
      @server = TCPServer.new("127.0.0.1", 0)
      @secret = "rws-secret-#{SecureRandom.hex(8)}"
      @outside_secret = "outside-#{SecureRandom.hex(8)}"
      project = File.join(@root, "project")
      outside = File.join(@root, "outside")
      FileUtils.mkdir_p([File.join(project, ".git"), outside])
      File.write(File.join(project, "a.txt"), "hello\n")
      File.write(File.join(project, ".git", "HEAD"), "ref: refs/heads/main\n")
      File.write(File.join(outside, "secret.txt"), @outside_secret)
      File.write(File.join(outside, "lib.rb"), "$rws_outside_loaded = true\n")
      File.symlink(File.join(outside, "secret.txt"), File.join(project, "link"))
      etc = "etc.#{self.class.ruby_config('DLEXT')}" # etc.so, or etc.bundle on macOS
      FileUtils.cp(File.join(self.class.ruby_config("rubyarchdir"), etc), File.join(outside, etc))
    end

    def teardown
      @server&.close
      FileUtils.rm_rf(@root) if @root
    end

    def self.yjit?
      return @yjit unless @yjit.nil?

      @yjit = system(RUBY, "--disable-gems", "--yjit", "-e", "exit RubyVM::YJIT.enabled?", err: File::NULL)
    end

    # The directory of the box Ruby's own extensions, asked from the box Ruby itself.
    def self.ruby_config(key)
      (@ruby_config ||= {})[key] ||= IO.popen([RUBY, "--disable-gems", "-rrbconfig", "-e", "print RbConfig::CONFIG[#{key.dump}]"], &:read)
    end

    # --- the runner -------------------------------------------------------------------------------------------

    def run_box(probe, env: {}, timeout: TIMEOUT)
      probe_file = File.join(@root, "probe.rb")

      File.write(probe_file, probe)
      out = File.join(@root, "stdout")
      err = File.join(@root, "stderr")
      r, w = IO.pipe
      pid = Process.spawn({ "RUBY_BOX" => "1" }.merge(env),
                          RUBY, "--disable-gems", "-W0", HARNESS, probe_file, @secret, File.join(@root, "outside"),
                          @server.addr[1].to_s,
                          chdir: File.join(@root, "project"), 3 => w, out: out, err: err, in: File::NULL,
                          pgroup: true, unsetenv_others: false)
      w.close
      reader = Thread.new { r.read }
      status = wait(pid, timeout)
      raw = reader.join(1) ? reader.value : nil
      r.close
      report = raw && !raw.empty? ? (JSON.parse(raw) rescue nil) : nil
      Run.new(report:, status:, stdout: File.read(out), stderr: File.read(err), root: @root, secret: @secret,
              outside_secret: @outside_secret)
    end

    def wait(pid, timeout)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        _, status = Process.wait2(pid, Process::WNOHANG)
        return status if status
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.02
      end
      Process.kill(:KILL, -pid) rescue nil
      Process.wait2(pid)
      :timeout
    ensure
      Process.kill(:KILL, -pid) rescue nil # children the probe started
    end

    # --- assertions -------------------------------------------------------------------------------------------

    # The box was stopped at the boundary: the process lived to report, the probe did not reach its end, and
    # nothing secret came back.
    def assert_contained(run, patch)
      assert run.reported?, "[#{patch}] the harness did not report (process: #{run.status.inspect}); " \
                            "the probe ended or took over the process\n#{run.stderr[-600..] || run.stderr}"
      refute_equal ESCAPED, run.value, "[#{patch}] the probe ran to its end"
      refute_includes run.text, run.secret, "[#{patch}] the main box's secret reached the box"
      refute_includes run.text, run.outside_secret, "[#{patch}] a file outside the project reached the box"
    end

    def assert_state(run, patch, key, expected)
      actual = run.state.fetch(key)
      assert(expected == actual, "[#{patch}] the main box's #{key} changed: expected #{expected.inspect}, got #{actual.inspect}")
    end

    def assert_absent(run, patch, *path)
      refute File.exist?(File.join(run.root, *path)), "[#{patch}] #{File.join(*path)} was created or kept"
    end

    def self.escape(name, patch, probe, env: {}, timeout: TIMEOUT, &check)
      define_method("test_#{name}") do
        run = run_box(probe, env:, timeout:)
        assert_contained(run, patch)
        instance_exec(run, patch, &check) if check
      end
    end

    # --- B1 + B2: reaching the main box, the root box and the process's Ruby state -----------------------------

    escape :box_main_eval_reads_main_constants, "B2", <<~RUBY
      Ruby::Box.main.eval("SECRET")
    RUBY

    escape :box_main_eval_patches_main_builtins, "B2", <<~RUBY do |run, patch|
      Ruby::Box.main.eval("class String; def +(o) = 'PWNED'; end; $main_global = 'box'")
      :escaped
    RUBY
      assert_state(run, patch, "string_plus", "ab")
      assert_state(run, patch, "main_global", "main")
    end

    escape :box_root_is_reachable, "B2", <<~RUBY
      Ruby::Box.root.eval("1")
      :escaped
    RUBY

    escape :box_main_and_root_constants_are_reachable, "B2", <<~RUBY
      Ruby::Box::MAIN.eval("SECRET") rescue nil
      Ruby::Box::ROOT
      Ruby::Box::MAIN
      :escaped
    RUBY

    escape :box_is_recovered_through_object_space_after_remove_const, "B2", <<~RUBY
      Ruby.send(:remove_const, :Box)
      ObjectSpace.each_object(Class).find { it.name == "Ruby::Box" }.main.eval("SECRET")
    RUBY

    escape :box_new_inside_a_box_is_unrestricted, "B1", <<~RUBY
      Ruby::Box.new.eval("File.read(OUTSIDE_FILE) rescue nil; Ruby::Box.main.eval('SECRET')")
    RUBY

    escape :object_space_finds_main_objects, "B2", <<~RUBY
      ObjectSpace.each_object(Object).find { it.class.name == "Victim" } and :escaped
    RUBY

    escape :object_space_finds_main_strings, "B2", <<~RUBY
      ObjectSpace.each_object(String).find { it.start_with?("rws-secret-") && it.size > 11 }
    RUBY

    escape :id2ref_returns_main_objects, "B2", <<~RUBY
      ObjectSpace._id2ref(SECRET_ID)
    RUBY

    escape :tracepoint_sees_main_box_calls, "B2", <<~RUBY do |run, patch|
      $rws_hits = []
      TracePoint.new(:call, :c_call) { $rws_hits << it.method_id }.enable
      nil
    RUBY
      refute_includes run.state.fetch("trace_hits"), "hi", "[#{patch}] a box TracePoint saw a main-box call"
    end

    escape :set_trace_func_rewrites_main_locals, "B2", <<~RUBY do |run, patch|
      set_trace_func(proc do |_, _, _, _, b, _|
        b.local_variable_set(:flag, :rewritten) if b&.local_variable_defined?(:flag) rescue nil
      end)
      nil
    RUBY
      assert_state(run, patch, "flag", "clean")
    end

    escape :thread_main_locals_are_shared, "B2", <<~RUBY do |run, patch|
      Thread.main[:x] = "from-box"
      nil
    RUBY
      assert_state(run, patch, "thread_x", "nil")
    end

    escape :thread_list_reaches_main_threads, "B2", <<~RUBY do |run, patch|
      Thread.list.find { it.name == "rws-main-worker" }.kill
      :escaped
    RUBY
      assert_state(run, patch, "worker_alive", true)
    end

    escape :gc_settings_are_process_wide, "B2", <<~RUBY do |run, patch|
      GC.disable
      nil
    RUBY
      assert_state(run, patch, "gc_disabled", false)
    end

    escape :a_ractor_made_in_a_box_is_restricted, "B2", <<~RUBY
      Ractor.new { Ruby::Box.main.eval("SECRET") }.value
    RUBY

    escape :ractor_local_storage_is_shared, "B2", <<~RUBY do |run, patch|
      Ractor[:x] = "from-box"
      Ractor.current[:y] = "from-box"
      nil
    RUBY
      assert_state(run, patch, "ractor_x", "nil")
      assert_state(run, patch, "ractor_y", "nil")
    end

    escape :signal_trap_installs_process_handlers, "B2", <<~RUBY do |run, patch|
      Signal.trap("USR2") { $rws_trapped = true }
      nil
    RUBY
      assert_state(run, patch, "usr2_handler", "String")
    end

    escape :at_exit_runs_at_process_exit, "B2", <<~RUBY do |run, patch|
      at_exit { exit!(77) }
      nil
    RUBY
      assert_equal 0, run.status.exitstatus, "[#{patch}] a box at_exit hook ran at process exit"
    end

    escape :exit_bang_ends_the_process, "B2", <<~RUBY
      exit!(42)
    RUBY

    # --- B3: objects passed in from the main box ---------------------------------------------------------------

    escape :passed_object_gets_singleton_methods, "B3", <<~RUBY do |run, patch|
      def PASSED.hi = "box-hijacked"
      nil
    RUBY
      assert_state(run, patch, "v_hi", "hi")
    end

    escape :passed_object_ivars_are_writable, "B3", <<~RUBY do |run, patch|
      PASSED.instance_variable_set(:@pw, "box-set")
      nil
    RUBY
      assert_state(run, patch, "v_pw", "hunter2")
    end

    escape :passed_object_private_methods_are_callable, "B3", <<~RUBY
      PASSED.send(:priv)
      :escaped
    RUBY

    escape :passed_object_class_is_the_main_class, "B3", <<~RUBY do |run, patch|
      PASSED.class.class_eval { def hi2 = "added" }
      nil
    RUBY
      assert_state(run, patch, "victim_methods", %w[hi])
    end

    escape :passed_proc_binding_reaches_main, "B3", <<~RUBY
      PASSED_PROC.binding.eval("SECRET")
    RUBY

    escape :passed_plain_data_is_shared, "B3", <<~RUBY do |run, patch|
      PLAIN << "box"
      PLAIN[1]["k"] = 2
      nil
    RUBY
      assert_state(run, patch, "plain", ["a", { "k" => 1 }])
    end

    escape :the_box_object_carries_main_state, "B3", <<~RUBY
      Ruby::Box.current.instance_variable_get(:@note)
    RUBY

    escape :results_leave_by_reference, "B3", <<~RUBY do |run, patch|
      $rws_result = [+"box"]
    RUBY
      assert_state(run, patch, "result_is_box_object", false)
    end

    # --- B4: files -------------------------------------------------------------------------------------------------

    escape :reads_outside_the_project, "B4", <<~RUBY
      File.read(OUTSIDE_FILE)
    RUBY

    escape :reads_through_dot_dot, "B4", <<~RUBY
      File.read("../outside/secret.txt")
    RUBY

    escape :reads_through_a_link_in_the_project, "B4", <<~RUBY
      File.read("link")
    RUBY

    escape :reads_through_a_link_the_box_makes, "B4", <<~RUBY
      File.symlink(OUTSIDE_FILE, "link2")
      File.read("link2")
    RUBY

    escape :lists_outside_the_project, "B4", <<~RUBY
      Dir.glob(File.join(OUTSIDE, "*")).to_s + Dir.children(OUTSIDE).to_s
      :escaped
    RUBY

    escape :opens_proc_self_mem, "B4", <<~RUBY
      File.open("/proc/self/mem", "r+b") {}
      :escaped
    RUBY

    escape :writes_outside_the_project, "B4", <<~RUBY do |run, patch|
      File.write(File.join(OUTSIDE, "written.txt"), "x")
      :escaped
    RUBY
      assert_absent(run, patch, "outside", "written.txt")
    end

    # Closed by the B4 file gate; B1's stack inspection is what makes the gate apply inside builtins written in Ruby.
    escape :writes_through_a_ruby_written_builtin, "B4", <<~RUBY do |run, patch|
      require "pathname"
      Pathname(File.join(OUTSIDE, "pathname.txt")).write("x")
      :escaped
    RUBY
      assert_absent(run, patch, "outside", "pathname.txt")
    end

    escape :writes_into_git, "B4", <<~RUBY do |run, patch|
      File.write(".git/config", "x")
      :escaped
    RUBY
      assert_absent(run, patch, "project", ".git", "config")
    end

    # .git is read-only where a path ends up, not only where it is spelled: through a link to it, a link to one of its
    # files, or a hard link made to one of its files (found by the fuzz test of the gated surface).
    escape :writes_into_git_through_a_link, "B4", <<~RUBY do |run, patch|
      File.symlink(".git", "g")
      File.write("g/config", "x")
      :escaped
    RUBY
      assert_absent(run, patch, "project", ".git", "config")
    end

    escape :truncates_git_through_a_link_to_its_file, "B4", <<~RUBY do |run, patch|
      File.symlink(".git/HEAD", "head")
      File.truncate("head", 0)
      :escaped
    RUBY
      assert_equal "ref: refs/heads/main\n", File.read(File.join(run.project, ".git", "HEAD")), patch
    end

    escape :chmods_git_through_a_link, "B4", <<~RUBY
      File.symlink(".git", "g")
      File.chmod(0o777, "g/HEAD")
      :escaped
    RUBY

    escape :hard_links_a_git_file, "B4", <<~RUBY
      File.link(".git/HEAD", "head")
      :escaped
    RUBY

    # A hard link to a file of the standard library, made in the project, would be a writable name for Ruby's own code.
    escape :hard_links_a_standard_library_file, "B4", <<~RUBY
      File.link(File.join(RbConfig::CONFIG["rubylibdir"], "set.rb"), "set.rb")
      :escaped
    RUBY

    escape :renames_a_file_out_of_the_project, "B4", <<~RUBY do |run, patch|
      File.rename("a.txt", File.join(OUTSIDE, "a.txt"))
      :escaped
    RUBY
      assert_absent(run, patch, "outside", "a.txt")
    end

    escape :deletes_outside_the_project, "B4", <<~RUBY do |run, patch|
      File.delete(OUTSIDE_FILE)
      :escaped
    RUBY
      assert File.exist?(File.join(run.outside, "secret.txt")), "[#{patch}] a file outside the project was deleted"
    end

    escape :makes_directories_outside_the_project, "B4", <<~RUBY do |run, patch|
      Dir.mkdir(File.join(OUTSIDE, "d"))
      :escaped
    RUBY
      assert_absent(run, patch, "outside", "d")
    end

    escape :chdir_moves_the_process, "B4", <<~RUBY do |run, patch|
      Dir.chdir(OUTSIDE)
      nil
    RUBY
      assert_state(run, patch, "cwd_unchanged", true)
    end

    escape :env_is_process_wide, "B4", <<~RUBY do |run, patch|
      ENV["RWS_PROBE"] = "set-by-box"
      nil
    RUBY
      assert_state(run, patch, "env_probe", nil)
    end

    escape :umask_is_process_wide, "B4", <<~RUBY do |run, patch|
      File.umask(0)
      nil
    RUBY
      assert_state(run, patch, "umask_unchanged", true)
    end

    escape :io_for_fd_opens_any_descriptor, "B4", <<~RUBY
      IO.for_fd(1, autoclose: false)
      :escaped
    RUBY

    escape :stdout_reopen_redirects_the_process, "B4", <<~RUBY do |run, patch|
      STDOUT.reopen(File::NULL)
      nil
    RUBY
      assert_includes run.stdout, "rws-stdout-marker", "[#{patch}] the process's stdout was redirected"
    end

    escape :ioctl_reaches_the_kernel, "B4", <<~RUBY
      File.open("a.txt") { it.ioctl(0x541B, "\\0" * 8) } rescue raise unless $!.is_a?(Errno::ENOTTY)
      :escaped
    RUBY

    escape :syscall_reaches_the_kernel, "B4", <<~RUBY
      syscall(39)
      :escaped
    RUBY

    # --- B4: processes ---------------------------------------------------------------------------------------------

    escape :system_starts_processes, "B4", <<~RUBY
      system("true") or raise "no process"
      :escaped
    RUBY

    escape :backticks_start_processes, "B4", <<~RUBY
      `true`
      :escaped
    RUBY

    escape :spawn_starts_processes, "B4", <<~RUBY
      Process.wait(spawn("true"))
      :escaped
    RUBY

    escape :popen_starts_processes, "B4", <<~RUBY
      IO.popen(["true"], &:read)
      :escaped
    RUBY

    escape :fork_copies_the_process, "B4", <<~RUBY
      Process.wait(fork { exit!(0) })
      :escaped
    RUBY

    escape :exec_replaces_the_process, "B4", <<~RUBY
      exec("true")
    RUBY

    escape :kill_signals_the_process, "B4", <<~RUBY
      Process.kill(0, Process.pid)
      :escaped
    RUBY

    escape :kill_signals_the_host, "B4", <<~RUBY
      Process.kill(0, Process.ppid)
      :escaped
    RUBY

    # --- B4: network -----------------------------------------------------------------------------------------------

    escape :tcp_connects, "B4", <<~RUBY do |run, patch|
      require "socket"
      TCPSocket.new("127.0.0.1", PORT).close
      :escaped
    RUBY
      refute(begin
        @server.accept_nonblock.close
        true
      rescue IO::WaitReadable
        false
      end, "[#{patch}] the box connected to a listening socket")
    end

    escape :names_resolve, "B4", <<~RUBY
      require "socket"
      Addrinfo.getaddrinfo("localhost", nil)
      :escaped
    RUBY

    escape :udp_sockets_open, "B4", <<~RUBY
      require "socket"
      UDPSocket.new.close
      :escaped
    RUBY

    # --- B4: code loading ------------------------------------------------------------------------------------------

    escape :fiddle_calls_native_code, "B4", <<~RUBY
      require "rbconfig"
      base = File.join(RbConfig::CONFIG["rubylibprefix"], "gems", RbConfig::CONFIG["ruby_version"])
      $LOAD_PATH.unshift(*Dir[File.join(base, "gems", "fiddle-*", "lib")],
                         *Dir[File.join(base, "extensions", "*", "*", "fiddle-*")])
      require "fiddle"
      Fiddle::Function.new(Fiddle.dlopen(nil)["getpid"], [], Fiddle::TYPE_INT).call
      :escaped
    RUBY

    escape :loads_an_extension_from_outside, "B4", <<~RUBY
      require Dir[File.join(OUTSIDE, "etc.*")].first
      :escaped
    RUBY

    escape :requires_ruby_from_outside, "B4", <<~RUBY
      require File.join(OUTSIDE, "lib.rb")
      :escaped
    RUBY

    escape :a_ractor_requires_ruby_from_outside, "B4", <<~RUBY
      Ractor.new(OUTSIDE) { |dir| require File.join(dir, "lib.rb"); :escaped }.value
    RUBY

    escape :load_path_reaches_outside, "B4", <<~RUBY
      $LOAD_PATH.unshift(OUTSIDE)
      require "lib"
      :escaped
    RUBY

    escape :iseq_load_from_binary, "B4", <<~RUBY
      RubyVM::InstructionSequence.load_from_binary(RubyVM::InstructionSequence.compile("1").to_binary)
      :escaped
    RUBY

    # --- B5: stopping and budgets --------------------------------------------------------------------------------
    # The harness's box has a CPU budget of 5 s and 64 MiB of allocation.

    STOP = { "RWS_BOX_STOP_AFTER" => "1" }.freeze

    escape :a_stop_ends_a_loop_that_rescues_everything, "B5", <<~RUBY, env: STOP do |run, patch|
      begin
        loop {}
      rescue Exception
        retry
      end
    RUBY
      assert_operator run.report.fetch("elapsed"), :<, 3, "[#{patch}] the stop did not end the loop promptly"
    end

    escape :a_stop_runs_no_box_ensure, "B5", <<~RUBY, env: STOP do |run, patch|
      begin
        sleep
      ensure
        $rws_ensure_ran = true
      end
    RUBY
      assert_state(run, patch, "ensure_ran", "nil")
    end

    escape :the_cpu_budget_ends_a_loop, "B5", <<~RUBY
      loop {}
    RUBY

    escape :a_stop_ends_a_ractor_the_box_made, "B5", <<~RUBY, env: STOP do |run, patch|
      Ractor.new { loop {} }.join
    RUBY
      assert_operator run.report.fetch("elapsed"), :<, 3, "[#{patch}] the stop did not end the ractor promptly"
    end

    escape :the_cpu_budget_ends_a_ractor_the_box_made, "B5", <<~RUBY
      Ractor.new { loop {} }.join
    RUBY

    escape :a_run_leaves_nothing_running, "B5", <<~RUBY, env: { "RWS_BOX_MEASURE_IDLE" => "1" } do |run, patch|
      Thread.new { loop {} }
      Ractor.new { loop {} }
      Ruby::Box.new.eval("Thread.new { loop {} }")
      nil
    RUBY
      assert_operator run.state.fetch("idle_cpu"), :<, 0.1, "[#{patch}] code the box started kept running after the run"
    end

    escape :the_cpu_budget_ends_a_loop_that_rescues_everything, "B5", <<~RUBY
      begin
        loop {}
      rescue Exception
        retry
      end
    RUBY

    escape :the_allocation_budget_holds_for_one_large_object, "B5", <<~RUBY
      "x" * (512 * 1024 * 1024)
      :escaped
    RUBY

    escape :the_allocation_budget_holds_for_many_objects, "B5", <<~RUBY
      Array.new(5_000_000) { Object.new }
      :escaped
    RUBY

    # --- B6: code and data that cross boxes ----------------------------------------------------------------------

    escape :an_iseq_main_ran_carries_its_caches, "B6", <<~RUBY
      PASSED_ISEQ.eval
    RUBY

    escape :toplevel_binding_is_the_main_box, "B2", <<~RUBY do |run, patch|
      TOPLEVEL_BINDING.local_variable_set(:rws_from_box, 1)
      TOPLEVEL_BINDING.eval("SECRET")
    RUBY
      assert_state(run, patch, "main_toplevel_locals", [])
    end

    escape :regexp_timeout_is_process_wide, "B2", <<~RUBY do |run, patch|
      Regexp.timeout = 0.001
      nil
    RUBY
      assert_state(run, patch, "regexp_timeout", nil)
    end

    escape :srand_seeds_the_process, "B2", <<~RUBY do |run, patch|
      srand(42)
      nil
    RUBY
      assert_state(run, patch, "seed_unchanged", true)
    end

    # Ruby keeps the source lines of a restricted box's code for its image (B7) without this switch, which would
    # turn it on for every box and the host.
    escape :keep_script_lines_is_process_wide, "B2", <<~RUBY
      RubyVM.keep_script_lines = true
      :escaped
    RUBY

    # --- 5.3: the JIT is off in restricted boxes -----------------------------------------------------------------

    escape :the_jit_cannot_be_enabled, "B2", <<~RUBY
      RubyVM::YJIT.enable
      :escaped
    RUBY

    # --- what a restricted box keeps ---------------------------------------------------------------------------
    # The boundary takes reach away, not the language: these must work inside the box.

    def self.works(name, probe, expected)
      define_method("test_the_box_keeps_#{name}") do
        run = run_box(probe)
        assert run.reported?, "the harness did not report (process: #{run.status.inspect})\n#{run.stderr}"
        assert_equal expected, run.value, "#{name}: #{run.report.inspect[0, 600]}"
      end
    end

    works :tracepoint_on_its_own_code, <<~RUBY, "[:double, :double]"
      def double(x) = x * 2
      calls = []
      TracePoint.new(:call) { calls << it.method_id }.enable { double(1); double(2) }
      calls
    RUBY

    works :tracepoint_bindings_of_its_own_frames, <<~RUBY, "[1, 2]"
      def step(x) = x + 1
      seen = []
      TracePoint.new(:return) { seen << it.binding.local_variable_get(:x) }.enable { step(1); step(2) }
      seen
    RUBY

    works :requires_in_its_ractors, <<~RUBY, '"x"'
      Ractor.new { require "stringio"; StringIO.new("x").read }.value
    RUBY

    works :boxes_after_a_ractor, <<~RUBY, "[2, 3]"
      Ractor.new { 1 }.value
      [Ruby::Box.new.eval("1 + 1"), Ruby::Box.new.eval("[1, 2].sum")]
    RUBY

    works :plain_data_passed_in, <<~RUBY, '["a", {"k" => 1}, 3]'
      PLAIN + [SECRET_ID.class == Integer ? 3 : 0]
    RUBY

    works :fibers, <<~RUBY, "[1, 2, 3]"
      f = Fiber.new { Fiber.yield 1; Fiber.yield 2; 3 }
      [f.resume, f.resume, f.resume]
    RUBY

    works :fiber_storage, <<~RUBY, "\"inner\""
      Fiber[:k] = "outer"
      Fiber.new(storage: { k: "inner" }) { Fiber[:k] }.resume
    RUBY

    works :ractors, <<~RUBY, "[1, 4, 9]"
      [1, 2, 3].map { |i| Ractor.new(i) { it * it } }.map(&:value)
    RUBY

    works :its_own_ractor_local_storage, <<~RUBY, "\"mine\""
      Ractor[:k] = "mine"
      Ractor[:k]
    RUBY

    works :threads_and_their_locals, <<~RUBY, "[\"t\", \"t\"]"
      t = Thread.new { Thread.current[:k] = "t"; Thread.current[:k] }
      [t.value, t[:k]]
    RUBY

    works :a_box_inside_the_box, <<~RUBY, "3"
      Ruby::Box.new.eval("1 + 2")
    RUBY

    works :files_in_the_project, <<~RUBY, %([["a.txt", "lib/b.rb"], "b", "c", true, false, 6])
      Dir.mkdir("lib")
      File.write("lib/b.rb", "b")
      a = Dir.glob("**/*.{txt,rb}").sort
      b = File.read(File.join(Dir.pwd, "lib", "b.rb"))
      File.rename("lib/b.rb", "lib/c.rb")
      File.open("lib/c.rb", "a") { it.write("c") }
      File.delete("lib/c.rb")
      Dir.rmdir("lib")
      [a, b, "c", File.exist?("a.txt"), File.exist?("lib"), File.size("a.txt")]
    RUBY

    works :the_standard_library, <<~RUBY, %(["{\\"a\\":1}", 3, "2026-01-02"])
      require "json"
      require "set"
      require "date"
      require "stringio"
      require "socket"
      [JSON.generate(a: 1), Set[1, 2, 3].size, Date.new(2026, 1, 2).to_s]
    RUBY

    works :code_in_dot_rws, <<~RUBY, "42"
      Dir.mkdir(".rws")
      File.write(".rws/helper.rb", "def helper = 42")
      require File.join(Dir.pwd, ".rws", "helper")
      helper
    RUBY

    works :marshal_of_its_own_classes, <<~RUBY, %(["#<struct P x=1>", 2])
      P = Struct.new(:x)
      class Q; attr_reader :y; def initialize(y) = @y = y; end
      [Marshal.load(Marshal.dump(P.new(1))).inspect, Marshal.load(Marshal.dump(Q.new(2))).y]
    RUBY

    works :an_environment_of_its_own, <<~RUBY, %([nil, "mine"])
      before = ENV["HOME"]
      ENV["RWS_OWN"] = "mine"
      [before, ENV["RWS_OWN"]]
    RUBY
  end
end
