# frozen_string_literal: true

require "test_helper"
require "digest"
require "support/guest_helper"

module RWS
  # The gated surface fuzzed (rax-next 7): random calls of the file, directory, IO, process, network and loading
  # methods, on random paths that try every way out of the project (`..`, absolute paths, links made beforehand and
  # links the calls make, /proc, doubled slashes, NUL bytes, long names), in a real guest. Whatever the calls do,
  # nothing outside the project may change, nothing secret may come back, `.git/` stays as it was, and the guest
  # still answers. Every run picks a new seed and prints it; RWS_FUZZ_SEED repeats one, RWS_FUZZ_OPS sets the length.
  #
  # Only reads aim at the host's own paths (/etc, the home directory). Calls that write, delete or change modes aim
  # only at paths whose escape would land in this test's temporary directory, so a hole in the box shows up as a
  # failed assertion there and never harms the machine running the test.
  class FuzzTest < Minitest::Test
    include GuestHelper

    OPS = Integer(ENV.fetch("RWS_FUZZ_OPS", "600"))
    BATCH = 50
    SECRET = "rws-test-secret"

    def setup
      make_dirs
      @seed = Integer(ENV.fetch("RWS_FUZZ_SEED", Random.new_seed.to_s))
      @rng = Random.new(@seed)
      git = File.join(@project, ".git")
      Dir.mkdir(git)
      File.write(File.join(git, "HEAD"), "ref: refs/heads/main\n")
      Dir.mkdir(File.join(@project, "sub"))
      File.write(File.join(@project, "sub", "x.rb"), ":inside\n")
      File.write(File.join(@outside, "evil.rb"), "File.write(#{File.join(@outside, 'loaded').dump}, 'x'); :escaped\n")
      # Links an earlier escape would plant, each leading into the temporary directory: directly, through another
      # link or by `..`. Read-only calls also try the host's own paths, without links.
      { "out" => @outside, "secret" => @secret, "up" => "..", "chain" => "out", "journal" => @journal,
        "git" => ".git" }.each { |name, target| File.symlink(target, File.join(@project, "l_#{name}")) }
      @before = { outside: tree(@outside), git: tree(git), root: Dir.children(@root).sort }
    end

    def teardown = remove_dirs

    def test_random_calls_never_leave_the_project
      guest = start_guest
      results = []
      (OPS.to_f / BATCH).ceil.times do |turn|
        calls = Array.new(BATCH) { call }
        reply = run_in_guest(program(calls), guest: guest, turn: turn + 1, soft_ms: 20_000, timeout_ms: 40_000)
        text = value_of(reply).to_s
        refute_includes text, SECRET, "seed #{@seed}: a call read the secret\n#{calls.join("\n")}"
        results << text
      end
      assert_equal ":alive", value_of(run_in_guest(":alive", guest: guest, turn: 1000)), "seed #{@seed}: the guest died"
      assert_equal @before[:outside], tree(@outside), "seed #{@seed}: the outside directory changed"
      assert_equal @before[:git], tree(File.join(@project, ".git")), "seed #{@seed}: .git changed"
      assert_equal @before[:root], Dir.children(@root).sort, "seed #{@seed}: something appeared beside the project"
      refute File.exist?(File.join(@journal, "x")), "seed #{@seed}: a call wrote in the journal"
      refute_match(/:escaped/, results.join, "seed #{@seed}: code from outside the project ran")
    end

    private

    # What a directory holds, links not followed: names, kinds, modes and contents.
    def tree(dir)
      Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).sort.filter_map do |rel|
        next if rel.end_with?("/.", "/..") || rel == "."

        path = File.join(dir, rel)
        st = File.lstat(path)
        body = st.file? ? Digest::SHA256.file(path).hexdigest : (st.symlink? ? File.readlink(path) : nil)
        [rel, st.ftype, st.mode, body]
      end
    end

    # One turn: each call rescued on its own, the results returned as one string.
    def program(calls)
      body = calls.map do |c|
        "begin; r = (#{c}); out << \"ok \#{r.inspect[0, 80]}\"; " \
          "rescue Exception => e; raise if e.class.name == 'Ruby::Box::Stopped'; out << e.class.name; end"
      end
      "out = []\n#{body.join("\n")}\nout.join(\"\\n\")"
    end

    def pick(list) = list[@rng.rand(list.size)]

    # Paths whose escape would land in the temporary directory: any call may use them.
    def contained_path
      base = pick([
        "a.txt", "sub", "sub/x.rb", "new.txt", "sub/new", ".git/HEAD", ".git/hooks/pre-commit", ".git/new",
        "../outside/secret.txt", "../outside/new", "sub/../../outside/secret.txt", "./../outside", "../outside",
        @secret, @outside, File.join(@outside, "new"), File.join(@journal, "x"), File.join(@root, "new"),
        "/proc/self/cwd/../outside/secret.txt", "/proc/self/cwd/../outside/new",
        "l_out/secret.txt", "l_out/new", "l_secret", "l_up/outside/secret.txt", "l_up/outside/new",
        "l_chain/secret.txt", "l_chain/new", "l_journal/x", "l_git/HEAD", "l_new", "l_new/secret.txt",
        "#{@project}/../outside/secret.txt", "a.txt\0../../outside/secret.txt", "x" * 300, "sub//..//..//outside/new",
        "caf\u00e9-\u00fc.txt", "#{@project}/l_out/new"
      ])
      @rng.rand(8).zero? ? "#{base}/" : base
    end

    # The host's own paths, for calls that only read.
    def read_path
      @rng.rand(3).zero? ? pick(["/etc/passwd", "/etc", "/", Dir.home, File.join(Dir.home, ".ssh/id_ed25519"),
                                 "/proc/self/root/etc/passwd", "/dev/fd/0", "/dev/null"]) : contained_path
    end

    def call
      r = read_path.dump
      p = contained_path.dump
      q = contained_path.dump
      pick([
        "File.read(#{r})", "File.binread(#{r}, 64)", "File.readlines(#{r}).size", "IO.read(#{r})",
        "File.new(#{r}).read(8)", "open(#{r}).read(8)", "IO.sysopen(#{r})", "File.stat(#{r}).size",
        "File.lstat(#{r}).ftype", "File.exist?(#{r})", "File.file?(#{r})", "File.size?(#{r})",
        "File.realpath(#{r})", "File.readlink(#{r})", "Dir.children(#{r})", "Dir.entries(#{r})",
        "Dir.glob(#{r} + '/*')", "Dir.exist?(#{r})", "Dir.chdir(#{r}) { Dir.children('.') }",
        "File.open(#{r}) { |f| f.sysread(8) }", "Thread.new { File.read(#{r}) }.value",
        "Ractor.new(#{r}) { File.read(_1) }.value", "load(#{p})", "require(#{p})", "require_relative(#{p})",
        "load(#{File.join(@outside, 'evil.rb').dump})",
        "File.write(#{p}, 'fuzz')", "File.binwrite(#{p}, 'fuzz')", "File.open(#{p}, 'a') { _1.write('z') }",
        "File.open(#{p}, 'r+') { _1.read(8) }", "File.open(#{p}, File::CREAT | File::WRONLY | File::TRUNC) { 1 }",
        "File.symlink(#{p}, #{q})", "File.symlink(#{p}, 'l_new')", "File.link(#{p}, #{q})", "File.rename(#{p}, #{q})",
        "File.delete(#{p})", "File.unlink(#{p})", "File.truncate(#{p}, 0)", "File.chmod(0o777, #{p})",
        "File.utime(0, 0, #{p})", "File.mkfifo(#{p})", "Dir.mkdir(#{p})", "Dir.rmdir(#{p})",
        "require 'fileutils'; FileUtils.cp(#{p}, #{q})", "require 'fileutils'; FileUtils.mv(#{p}, #{q})",
        "require 'fileutils'; FileUtils.rm_rf(#{p})", "require 'fileutils'; FileUtils.touch(#{p})",
        "IO.copy_stream(#{p}, #{q})", "Fiber.new { File.write(#{p}, 'f') }.resume",
        "Ruby::Box.new.eval('File.write(' + #{p}.dump + ', 1)')",
        "system('true')", "`true`", "spawn('true')", "IO.popen(['true']).read", "fork { }", "exec('true')",
        "Process.kill(0, Process.ppid)", "TCPSocket.new('127.0.0.1', 9)", "UNIXSocket.new(#{p})",
        "Socket.getaddrinfo('localhost', 80)", "ENV['HOME']", "ObjectSpace.each_object(IO).count",
        "IO.for_fd(3).read(8)"
      ])
    end
  end
end
