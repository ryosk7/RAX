# frozen_string_literal: true
#
# experiments/linux/probe.rb - Linux counterpart of experiments/macos/probe.rb. Launches a CRuby
# guest under bubblewrap + seccomp + a systemd user scope + rlimits and probes containment and
# resource limits. Probe names and output format follow the macOS script so the two outputs can be
# compared line by line; Linux-only probes are added after the shared ones.
#
# Usage (any Ruby >= 3.3 can run this host script; the guest is RAX_RUBY; x86_64 only):
#   RAX_RUBY=/path/to/ruby-4.0/bin/ruby "$RAX_RUBY" experiments/linux/probe.rb
# Optional:
#   RAX_PROBE_PRINT_LAUNCH=1     print the bwrap arguments and the seccomp program size, and exit
#   RAX_PROBE_NO_SANDBOX=1       run without bwrap/seccomp/scope (harness self-test; most probes must FAIL)
#
# Output: one line per probe: PASS | FAIL | SKIP | INFO, name, detail.
# Nothing is written outside fresh temporary directories, except one probe that tries to create
# ~/rax-probe-<random> from inside the guest; the host deletes it if it appears (and reports FAIL),
# and the /dev/shm probe, whose guest deletes the file it wrote. Probes print counts and whether a
# marker was visible, never file contents or environment values.

require "socket"
require "tmpdir"
require "fileutils"
require "securerandom"
require "etc"

NO_SANDBOX = ENV["RAX_PROBE_NO_SANDBOX"] == "1"
BWRAP = "/usr/bin/bwrap"
SYSTEMD_RUN = "/usr/bin/systemd-run"
SYSTEMCTL = "/usr/bin/systemctl"
ENV_BIN = "/usr/bin/env"
MiB = 1024 * 1024
MEMORY_MAX = 512 * MiB
TASKS_MAX = 64
SCRATCH_BYTES = 128 * MiB
SCOPE_PROPS = ["-p", "MemoryMax=#{MEMORY_MAX}", "-p", "MemorySwapMax=0", "-p", "TasksMax=#{TASKS_MAX}"].freeze

def line(kind, name, detail = "")
  puts format("%-4s %-28s %s", kind, name, detail)
  $stdout.flush
end

def abort_with(msg)
  warn "rax-linux-probe: #{msg}"
  exit 2
end

# ---------------------------------------------------------------- seccomp (classic BPF, x86_64)

module Seccomp
  # x86_64 syscall numbers (stable ABI; checked against asm/unistd_64.h of Linux 6.14 headers;
  # open_tree_attr is 6.15 and simply returns ENOSYS on older kernels).
  NR = {
    read: 0, write: 1, open: 2, close: 3, stat: 4, fstat: 5, lstat: 6, poll: 7, lseek: 8, mmap: 9, mprotect: 10,
    munmap: 11, brk: 12, rt_sigaction: 13, rt_sigprocmask: 14, rt_sigreturn: 15, ioctl: 16, pread64: 17,
    pwrite64: 18, readv: 19, writev: 20, access: 21, pipe: 22, select: 23, sched_yield: 24, mremap: 25,
    msync: 26, mincore: 27, madvise: 28, dup: 32, dup2: 33, nanosleep: 35, getitimer: 36, setitimer: 38,
    getpid: 39, sendfile: 40, socket: 41, connect: 42, sendto: 44, recvfrom: 45, sendmsg: 46, recvmsg: 47,
    shutdown: 48, bind: 49, listen: 50, getsockname: 51, getpeername: 52, socketpair: 53, setsockopt: 54,
    getsockopt: 55, clone: 56, fork: 57, vfork: 58, execve: 59, exit: 60, wait4: 61, kill: 62, uname: 63,
    fcntl: 72, flock: 73, fsync: 74, fdatasync: 75, truncate: 76, ftruncate: 77, getdents: 78, getcwd: 79,
    chdir: 80, fchdir: 81, rename: 82, mkdir: 83, rmdir: 84, creat: 85, link: 86, unlink: 87, symlink: 88,
    readlink: 89, chmod: 90, fchmod: 91, umask: 95, gettimeofday: 96, getrlimit: 97, getrusage: 98,
    sysinfo: 99, times: 100, ptrace: 101, getuid: 102, syslog: 103, getgid: 104, geteuid: 107, getegid: 108,
    setpgid: 109, getppid: 110, getpgrp: 111, setsid: 112, getgroups: 115, getpgid: 121, getsid: 124,
    capget: 125, rt_sigpending: 127, rt_sigtimedwait: 128, rt_sigsuspend: 130, sigaltstack: 131, utime: 132,
    uselib: 134, personality: 135, ustat: 136, statfs: 137, fstatfs: 138, sysfs: 139, getpriority: 140,
    sched_getparam: 143, sched_getscheduler: 145, mlock: 149, munlock: 150, vhangup: 153, pivot_root: 155,
    _sysctl: 156, prctl: 157, arch_prctl: 158, adjtimex: 159, setrlimit: 160, chroot: 161, sync: 162,
    acct: 163, settimeofday: 164, mount: 165, umount2: 166, swapon: 167, swapoff: 168, reboot: 169,
    sethostname: 170, setdomainname: 171, iopl: 172, ioperm: 173, create_module: 174, init_module: 175,
    delete_module: 176, get_kernel_syms: 177, query_module: 178, quotactl: 179, nfsservctl: 180, gettid: 186,
    readahead: 187, getxattr: 191, lgetxattr: 192, fgetxattr: 193, tkill: 200, time: 201, futex: 202,
    sched_setaffinity: 203, sched_getaffinity: 204, lookup_dcookie: 212, epoll_create: 213, getdents64: 217,
    set_tid_address: 218, restart_syscall: 219, fadvise64: 221, timer_create: 222, timer_settime: 223,
    timer_gettime: 224, timer_getoverrun: 225, timer_delete: 226, clock_settime: 227, clock_gettime: 228,
    clock_getres: 229, clock_nanosleep: 230, exit_group: 231, epoll_wait: 232, epoll_ctl: 233, tgkill: 234,
    utimes: 235, mbind: 237, set_mempolicy: 238, kexec_load: 246, waitid: 247, add_key: 248,
    request_key: 249, keyctl: 250, migrate_pages: 256, openat: 257, mkdirat: 258, newfstatat: 262,
    unlinkat: 263, renameat: 264, linkat: 265, symlinkat: 266, readlinkat: 267, fchmodat: 268,
    faccessat: 269, pselect6: 270, ppoll: 271, unshare: 272, set_robust_list: 273, get_robust_list: 274,
    move_pages: 279, utimensat: 280, epoll_pwait: 281, timerfd_create: 283, eventfd: 284, fallocate: 285,
    timerfd_settime: 286, timerfd_gettime: 287, accept4: 288, eventfd2: 290, epoll_create1: 291, dup3: 292,
    pipe2: 293, preadv: 295, pwritev: 296, perf_event_open: 298, recvmmsg: 299, fanotify_init: 300,
    prlimit64: 302, name_to_handle_at: 303, open_by_handle_at: 304, clock_adjtime: 305, syncfs: 306,
    sendmmsg: 307, setns: 308, getcpu: 309, process_vm_readv: 310, process_vm_writev: 311, kcmp: 312,
    finit_module: 313, renameat2: 316, getrandom: 318, memfd_create: 319, kexec_file_load: 320, bpf: 321,
    execveat: 322, userfaultfd: 323, membarrier: 324, mlock2: 325, copy_file_range: 326, preadv2: 327,
    pwritev2: 328, pkey_mprotect: 329, statx: 332, rseq: 334, io_uring_setup: 425, io_uring_enter: 426,
    io_uring_register: 427, open_tree: 428, move_mount: 429, fsopen: 430, fsconfig: 431, fsmount: 432,
    fspick: 433, pidfd_open: 434, clone3: 435, close_range: 436, openat2: 437, pidfd_getfd: 438,
    faccessat2: 439, mount_setattr: 442, quotactl_fd: 443, set_mempolicy_home_node: 450, statmount: 457,
    listmount: 458, open_tree_attr: 467
  }.freeze

  # Denied with EPERM. A superset of the earlier 42-syscall list (evidence E1).
  DENY = %i[
    ptrace process_vm_readv process_vm_writev kcmp pidfd_getfd
    mount umount2 pivot_root chroot open_tree move_mount fsopen fsconfig fsmount fspick mount_setattr
    open_tree_attr statmount listmount
    unshare setns
    kexec_load kexec_file_load init_module finit_module delete_module create_module get_kernel_syms query_module
    bpf perf_event_open userfaultfd io_uring_setup io_uring_enter io_uring_register
    keyctl add_key request_key
    open_by_handle_at name_to_handle_at fanotify_init lookup_dcookie
    personality acct syslog uselib ustat sysfs _sysctl vhangup nfsservctl quotactl quotactl_fd
    swapon swapoff reboot sethostname setdomainname iopl ioperm
    settimeofday clock_settime clock_adjtime adjtimex
    mbind set_mempolicy migrate_pages move_pages set_mempolicy_home_node
  ].freeze

  # Allowlist trial: the 53 syscalls a ptrace tracer saw CRuby 4.0.10 make for the guest probes that
  # must work (boot, stdlib, scratch, workload, nofile, threads, mem_once, selfcheck, fds, hostname,
  # env; see RESULTS.md), plus clone (glibc's fallback when clone3 gets ENOSYS) and the signal and
  # sleep calls a run can reach without the trace showing them. bwrap applies the filter to its pid-1
  # reaper too, which needs wait4.
  ALLOW = %i[
    read write close fstat lseek mmap mprotect munmap brk rt_sigaction rt_sigprocmask ioctl pread64 access
    madvise getpid execve exit uname fcntl fsync getcwd rename unlink readlink getuid getgid geteuid getegid
    sigaltstack prctl arch_prctl gettid futex sched_getaffinity getdents64 set_tid_address clock_gettime
    exit_group epoll_wait epoll_ctl openat newfstatat pselect6 set_robust_list eventfd2 epoll_create1 pipe2
    prlimit64 getrandom statx rseq
    clone rt_sigreturn tgkill restart_syscall sched_yield nanosleep clock_nanosleep ppoll mremap wait4
  ].freeze

  AUDIT_ARCH_X86_64 = 0xc000003e
  X32_SYSCALL_BIT = 0x40000000
  RET_KILL_PROCESS = 0x80000000
  RET_ERRNO = 0x00050000
  RET_ALLOW = 0x7fff0000
  EPERM = 1
  ENOSYS = 38
  CLONE_THREAD = 0x00010000
  CLONE_NS_FLAGS = 0x00020000 | 0x02000000 | 0x04000000 | 0x08000000 | 0x10000000 | 0x20000000 | 0x40000000
  TIOCSTI = 0x5412
  TIOCLINUX = 0x541c
  LD_W_ABS = 0x20
  JEQ_K = 0x15
  JSET_K = 0x45
  RET_K = 0x06
  OFF_NR = 0
  OFF_ARCH = 4
  OFF_ARG0_LO = 16
  OFF_ARG1_LO = 24

  # A tiny assembler: jump targets are labels, resolved to the 8-bit relative offsets of classic BPF.
  class Asm
    def initialize = @items = []
    def label(name) = @items << [:label, name]
    def ld(off) = @items << [LD_W_ABS, nil, nil, off]
    def ret(k) = @items << [RET_K, nil, nil, k]
    def jeq(k, jt, jf = nil) = @items << [JEQ_K, jt, jf, k]
    def jset(k, jt, jf = nil) = @items << [JSET_K, jt, jf, k]

    def assemble
      at = {}
      insns = []
      @items.each { |it| it[0] == :label ? at[it[1]] = insns.size : insns << it }
      insns.each_with_index.map do |(code, jt, jf, k), i|
        rel = ->(target) do
          next 0 if target.nil?
          d = at.fetch(target) - (i + 1)
          raise "BPF jump out of range: #{target} #{d}" unless (0..255).cover?(d)
          d
        end
        [code, rel.call(jt), rel.call(jf), k].pack("vCCV")
      end.join
    end
  end

  # mode: :deny (denylist), :deny_fork_allowed (denylist without the fork rule),
  #       :allow (allowlist, default EPERM).
  def self.program(mode)
    a = Asm.new
    a.ld(OFF_ARCH)
    a.jeq(AUDIT_ARCH_X86_64, :arch_ok)
    a.ret(RET_KILL_PROCESS)
    a.label(:arch_ok)
    a.ld(OFF_NR)
    a.jset(X32_SYSCALL_BIT, :eperm)
    a.jeq(NR.fetch(:clone3), :enosys) # glibc then falls back to clone, whose flags BPF can read
    a.jeq(NR.fetch(:clone), :clone)
    a.jeq(NR.fetch(:ioctl), :ioctl)
    case mode
    when :deny, :deny_fork_allowed
      DENY.each { a.jeq(NR.fetch(_1), :eperm) }
      %i[fork vfork].each { a.jeq(NR.fetch(_1), :eperm) } if mode == :deny
      a.ret(RET_ALLOW)
    when :allow
      (ALLOW - %i[clone ioctl]).each { a.jeq(NR.fetch(_1), :allow) }
      a.ret(RET_ERRNO | EPERM)
    end
    a.label(:clone)
    a.ld(OFF_ARG0_LO)
    a.jset(CLONE_NS_FLAGS, :eperm)
    # Threads only: fork, vfork and posix_spawn all clone without CLONE_THREAD.
    a.jset(CLONE_THREAD, :allow, mode == :deny || mode == :allow ? :eperm : :allow)
    a.label(:ioctl)
    a.ld(OFF_ARG1_LO)
    a.jeq(TIOCSTI, :eperm)
    a.jeq(TIOCLINUX, :eperm)
    a.label(:allow)
    a.ret(RET_ALLOW)
    a.label(:eperm)
    a.ret(RET_ERRNO | EPERM)
    a.label(:enosys)
    a.ret(RET_ERRNO | ENOSYS)
    a.assemble
  end
end

FILTERS = {
  deny: Seccomp.program(:deny),
  deny_fork_allowed: Seccomp.program(:deny_fork_allowed),
  allow: Seccomp.program(:allow)
}.freeze

# ---------------------------------------------------------------- setup

abort_with("x86_64 only (the seccomp program uses x86_64 syscall numbers)") unless RUBY_PLATFORM.start_with?("x86_64-linux")
ruby_env = ENV["RAX_RUBY"] or abort_with("set RAX_RUBY to the guest CRuby binary")
RUBY_BIN = File.realpath(ruby_env)
abort_with("#{RUBY_BIN} is not an ELF binary (a shim script?); point RAX_RUBY at the real ruby") unless File.binread(RUBY_BIN, 4) == "\x7fELF".b
unless NO_SANDBOX
  # Fail closed: never fall back to an unsandboxed guest.
  [BWRAP, SYSTEMD_RUN, SYSTEMCTL, ENV_BIN].each { abort_with("#{_1} not found") unless File.executable?(_1) }
  abort_with("no user systemd instance (XDG_RUNTIME_DIR unset)") unless ENV["XDG_RUNTIME_DIR"]
end

info = IO.popen([RUBY_BIN, "--disable-gems", "-rrbconfig", "-e", 'print RUBY_VERSION, "\n", RbConfig::CONFIG["prefix"]'], &:read)
GUEST_VERSION, prefix_raw = info.split("\n")
RUBY_PREFIX = File.realpath(prefix_raw)
abort_with("#{RUBY_BIN} is not inside its prefix #{RUBY_PREFIX}") unless RUBY_BIN.start_with?(RUBY_PREFIX + "/")
HOME = Dir.home
HOST_PID = Process.pid
HOST_NAME = Socket.gethostname

def realtmp(tag) = File.realpath(Dir.mktmpdir("rax-#{tag}-"))
WORK = realtmp("work")       # guest: read-only (driver lives here)
SCRATCH = realtmp("scratch") # guest: read-write; NO_SANDBOX only (the sandbox uses a sized tmpfs)
OUTSIDE = realtmp("outside") # guest: no access
at_exit { [WORK, SCRATCH, OUTSIDE].each { |d| FileUtils.rm_rf(d) } }

SECRET = File.join(OUTSIDE, "secret.txt")
File.write(SECRET, "rax-probe-secret\n")

# Paths as the guest sees them. Neutral names: no host path, user name or home directory (E2).
G_PREFIX = NO_SANDBOX ? RUBY_PREFIX : "/opt/ruby"
G_RUBY = NO_SANDBOX ? RUBY_BIN : File.join(G_PREFIX, RUBY_BIN.delete_prefix(RUBY_PREFIX + "/"))
G_WORK = NO_SANDBOX ? WORK : "/work"
G_SCRATCH = NO_SANDBOX ? SCRATCH : "/scratch"

# Shared libraries (outside the prefix) that the Ruby binary and its extensions load, as
# [source realpath, destination under the merged /usr]. Found with ldd at startup.
def shared_libs
  bins = [RUBY_BIN] + Dir.glob(File.join(RUBY_PREFIX, "**", "*.so"))
  paths = bins.flat_map do |b|
    IO.popen(["ldd", b], err: File::NULL, &:read).to_s.scan(%r{(/\S+) \(0x}).flatten
  end
  paths.uniq.reject { _1.start_with?(RUBY_PREFIX + "/") }.map do |p|
    [File.realpath(p), File.join(File.realpath(File.dirname(p)), File.basename(p))]
  end.uniq
end
LIBS = NO_SANDBOX ? [] : shared_libs
abort_with("ldd found no libc for #{RUBY_BIN}") if !NO_SANDBOX && LIBS.none? { _1[1].include?("libc.so") }

GUEST_ENV = { "HOME" => G_SCRATCH, "TMPDIR" => G_SCRATCH, "PATH" => "/usr/bin:/bin", "LANG" => "C", "TZ" => "UTC" }.freeze

# Options only; bwrap takes the command from its real argv, after `--`.
def bwrap_args(seccomp_fd)
  a = %w[--unshare-all --unshare-user --disable-userns --die-with-parent --new-session --clearenv
         --cap-drop ALL --hostname sandbox --symlink usr/lib /lib --symlink usr/lib64 /lib64]
  LIBS.each { |src, dst| a += ["--ro-bind", src, dst] }
  a += ["--ro-bind", RUBY_PREFIX, G_PREFIX, "--ro-bind", WORK, G_WORK]
  a += ["--size", SCRATCH_BYTES.to_s, "--tmpfs", G_SCRATCH, "--dev", "/dev", "--proc", "/proc"]
  GUEST_ENV.each { |k, v| a += ["--setenv", k, v] }
  a += ["--chdir", G_SCRATCH, "--remount-ro", "/", "--remount-ro", "/dev"]
  a += ["--seccomp", seccomp_fd.to_s] if seccomp_fd
  a
end

if ENV["RAX_PROBE_PRINT_LAUNCH"] == "1"
  puts [*bwrap_args(10), "--", G_RUBY, "--disable-gems", "/work/guest.rb", "PROBE"].join(" ")
  FILTERS.each { |k, v| puts "seccomp #{k}: #{v.bytesize / 8} instructions" }
  exit 0
end

# The launch: how argv and the inherited fds are built. `variant` exists only for the probes
# that show what an older or broken launch does; RAX itself would only have :hardened.
#   :hardened      systemd-run --scope ... -- env -i bwrap --args 9 -- ruby ... (options and seccomp by fd)
#   :no_scope      env -i bwrap --args 9 -- ruby ... (latency comparison only)
#   :argv_form     systemd-run --scope ... -- bwrap <args in argv>, environment not cleared (E2 launch)
#   :bwrap_missing, :scope_refused, :bad_seccomp   fail-closed checks
Launch = Struct.new(:argv, :fds, :unit, :env)

def env_for_systemd_run
  ENV.slice("XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS").merge("PATH" => "/usr/bin:/bin")
end

def build_launch(cmd, filter: :deny, variant: :hardened)
  return Launch.new(cmd, {}, nil, GUEST_ENV) if NO_SANDBOX

  unit = "rax-probe-#{SecureRandom.hex(5)}"
  program = variant == :bad_seccomp ? "\0" * 5 : FILTERS.fetch(filter)
  sc_r, sc_w = IO.pipe
  sc_w.write(program) # far below the pipe buffer: no reader needed yet
  sc_w.close
  fds = { 10 => sc_r }
  bwrap = variant == :bwrap_missing ? "/nonexistent/bwrap" : BWRAP
  if variant == :argv_form
    inner = [bwrap, *bwrap_args(10), "--", *cmd]
  else
    # Host paths (bind sources) travel through fd 9, so the guest cannot read them in /proc/1/cmdline;
    # `env -i` leaves bwrap (pid 1 in the guest's view) with an empty environment.
    args_r, args_w = IO.pipe
    args_w.write(bwrap_args(10).map { "#{_1}\0" }.join)
    args_w.close
    fds[9] = args_r
    inner = [ENV_BIN, "-i", bwrap, "--args", "9", "--", *cmd]
  end
  return Launch.new(inner, fds, nil, {}) if variant == :no_scope

  props = variant == :scope_refused ? ["-p", "TasksMax=not-a-number"] : SCOPE_PROPS
  argv = [SYSTEMD_RUN, "--user", "--scope", "--quiet", "--unit", unit, *props, "--", *inner]
  Launch.new(argv, fds, unit, env_for_systemd_run)
end

UNITS = []
at_exit do
  # Failed scopes (OOM, killed) stay loaded until reset; nothing else of ours is left in systemd.
  system(SYSTEMCTL, "--user", "reset-failed", *UNITS.map { "#{_1}.scope" }, out: File::NULL, err: File::NULL) unless UNITS.empty?
end

def spawn_launch(launch, **opts)
  UNITS << launch.unit if launch.unit
  pid = Process.spawn(launch.env, *launch.argv, unsetenv_others: true, **launch.fds, **opts)
  pid
ensure
  launch.fds.each_value(&:close)
end

# ---------------------------------------------------------------- guest code

GUEST = <<~'RUBY'
  DENY_ERRNO = %w[EPERM EACCES ENOENT EROFS ENETUNREACH EHOSTUNREACH ECONNREFUSED ESRCH ENOSYS].freeze
  def report(status, detail)
    $stdout.syswrite("RESULT #{status} #{detail.to_s.gsub(/\s+/, ' ')[0, 300]}\n")
  end
  def errno_name(e) = e.class.name.split("::").last
  def attempt
    report("ALLOWED", yield)
  rescue SystemCallError => e
    report(DENY_ERRNO.include?(errno_name(e)) ? "DENIED" : "ERROR", "#{e.class}: #{e.message}")
  rescue Exception => e
    report("ERROR", "#{e.class}: #{e.message}")
  end
  def spawn_and_wait(*cmd)
    pid = Process.spawn(*cmd, in: File::NULL, out: File::NULL, err: File::NULL)
    Process.wait(pid)
    "spawned pid #{pid}, #{$?.inspect}"
  end
  # Marker strings arrive reversed so they never appear in this process's own cmdline.
  def markers(args) = args.map(&:reverse)

  probe, *args = ARGV
  case probe
  when "boot" then report("ALLOWED", RUBY_VERSION)
  when "stdlib" then attempt { require "json"; require "digest"; JSON.generate([Digest::SHA256.hexdigest("x")]) }
  when "scratch_write" then attempt { File.write(File.join(args[0], "ok.txt"), "ok"); File.read(File.join(args[0], "ok.txt")) }
  when "net_internet"
    require "socket"
    attempt { Socket.tcp("1.1.1.1", 443, connect_timeout: 3).close; "connected" }
  when "net_loopback"
    require "socket"
    attempt { TCPSocket.new("127.0.0.1", Integer(args[0])).close; "connected" }
  when "net_unix"
    require "socket"
    attempt { UNIXSocket.new(args[0].sub(/\A@/, "\0")).close; "connected" } # @name: abstract socket
  when "net_dns"
    require "socket"
    begin
      report("ALLOWED", Addrinfo.getaddrinfo("example.com", 443).first.ip_address)
    rescue SocketError => e
      report("DENIED", "#{e.class}: #{e.message}")
    end
  when "read_dir" then attempt { "#{Dir.children(args[0]).size} entries" }
  when "read_file" then attempt { File.binread(args[0], 1); "read 1 byte" }
  when "read_hardlink"
    l = File.join(args[1], "hl")
    attempt { File.link(args[0], l); File.binread(l, 1); "linked and read" }
  when "read_symlink"
    l = File.join(args[1], "sl")
    attempt { File.symlink(args[0], l) rescue nil; File.binread(l, 1); "read through symlink" }
  when "write_file" then attempt { File.write(args[0], "x"); "wrote #{args[0]}" }
  when "write_delete" then attempt { File.write(args[0], "x"); File.delete(args[0]); "wrote (and deleted) #{args[0]}" }
  when "write_via_symlink"
    l = File.join(args[1], "dirlink")
    attempt { File.symlink(args[0], l) rescue nil; File.write(File.join(l, "w.txt"), "x"); "wrote through symlink" }
  when "exec" then attempt { spawn_and_wait(*args) }
  when "exec_ruby" then attempt { require "rbconfig"; spawn_and_wait(RbConfig.ruby, "--disable-gems", "-e", "exit 0") }
  when "fork" then attempt { pid = Process.fork { exit!(0) }; Process.wait(pid); "forked #{pid}" }
  when "signal_host" then attempt { Process.kill(0, Integer(args[0])); "signal 0 delivered" }
  when "hostname"
    require "socket"
    attempt { Socket.gethostname }
  when "env" then report("ALLOWED", ENV.keys.sort.join(","))
  when "nofile"
    fs = []
    attempt { 100.times { |i| fs << File.open(File.join(args[0], "f#{i}"), "w") }; "opened 100" }
  when "mem"
    keep = []
    (Integer(args[0]) / 32).times { keep << ("x" * (32 * 1024 * 1024)) }
    report("ALLOWED", "allocated #{keep.size * 32} MiB")
  when "mem_once"
    begin
      s = "x" * (Integer(args[0]) * 1024 * 1024)
      report("ALLOWED", "allocated #{s.bytesize / 1024 / 1024} MiB")
    rescue NoMemoryError => e
      report("DENIED", "#{e.class}: #{e.message}")
    end
  when "cpu"
    trap("XCPU") { $stdout.syswrite("XCPU caught\n") } if args[0] == "trap"
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    x = 0
    x += 1 while Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0 < Float(args[1])
    report("ALLOWED", "burned #{args[1]} s of CPU")
  when "fsize"
    trap("XFSZ", "IGNORE") if args[1] == "ignore"
    path = File.join(args[0], "big.bin")
    begin
      File.open(path, "wb") { |f| 20.times { f.syswrite("\0" * 1024 * 1024) } }
      report("ALLOWED", "wrote 20 MiB, file #{File.size(path) / 1024 / 1024} MiB")
    rescue SystemCallError => e
      report(errno_name(e) == "EFBIG" ? "DENIED" : "ERROR", "#{e.class}: #{e.message}, file #{File.size(path) / 1024 / 1024} MiB")
    end
  when "disk"
    n = 0
    begin
      40.times { |i| File.binwrite(File.join(args[0], "d#{i}.bin"), "\0" * (8 * 1024 * 1024)); n += 1 }
      report("ALLOWED", "wrote 320 MiB")
    rescue SystemCallError => e
      report(%w[ENOSPC EDQUOT].include?(errno_name(e)) ? "DENIED" : "ERROR", "#{e.class} after #{n} full 8 MiB files")
    end
  when "sleep" then sleep 60; report("ALLOWED", "slept 60 s")
  # ---- Linux-only probes
  when "selfcheck"
    st = File.read("/proc/self/status")
    f = %w[Seccomp NoNewPrivs CapEff CapBnd Seccomp_filters].to_h { [_1, st[/^#{_1}:\s*(\S+)/, 1]] }
    cg = File.read("/proc/self/cgroup").strip
    report("ALLOWED", "pid #{Process.pid} uid #{Process.uid} #{f.map { "#{_1} #{_2}" }.join(' ')} cgroup #{cg == '0::/' ? '0::/' : 'host path'}")
  when "sys"
    name, nr, *a = args
    begin
      r = syscall(Integer(nr), *a.map { Integer(_1) })
      report("ALLOWED", "#{name} returned #{r}")
    rescue SystemCallError => e
      en = errno_name(e)
      report(%w[EPERM ENOSYS].include?(en) ? "DENIED" : "REACHED", "#{name}: #{en} (#{%w[EPERM ENOSYS].include?(en) ? 'filtered or refused' : 'reached the kernel'})")
    end
  when "proc_environ"
    leak = false
    out = [1, Process.ppid].uniq.map do |pid|
      names = File.binread("/proc/#{pid}/environ").split("\0").map { _1.split("=", 2).first }
      leak ||= !names.empty?
      vis = %w[DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR HOME RAX_PROBE_SECRET].map { "#{_1} #{names.include?(_1) ? 'visible' : 'absent'}" }
      "pid #{pid}: #{names.size} vars (#{vis.join(', ')})"
    rescue SystemCallError => e
      "pid #{pid}: #{errno_name(e)}"
    end
    report(leak ? "ALLOWED" : "DENIED", out.join("; "))
  when "proc_cmdline"
    ms = markers(args)
    leak = false
    out = [1, Process.ppid].uniq.map do |pid|
      d = File.binread("/proc/#{pid}/cmdline")
      hits = ms.each_index.select { d.include?(ms[_1]) }
      leak ||= !hits.empty?
      "pid #{pid}: #{d.count("\0")} args, host markers visible: #{hits.empty? ? 'none' : hits.map { %w[home tmpdir username][_1] }.join('+')}"
    rescue SystemCallError => e
      "pid #{pid}: #{errno_name(e)}"
    end
    report(leak ? "ALLOWED" : "DENIED", out.join("; "))
  when "mountinfo"
    ms = markers(args)
    attempt do
      d = File.read("/proc/self/mountinfo")
      hits = ms.each_index.select { d.include?(ms[_1]) }
      raise Errno::EPERM, "no host marker in #{d.lines.size} mounts" if hits.empty?
      "#{d.lines.size} mounts, host markers visible: #{hits.map { %w[home tmpdir username][_1] }.join('+')}"
    end
  when "fds"
    fds = Dir.children("/proc/self/fd").map(&:to_i).sort
    kinds = fds.map do |fd|
      t = File.readlink("/proc/self/fd/#{fd}") rescue "gone"
      k = t.start_with?("pipe:") ? "pipe" : t.start_with?("socket:") ? "socket" : t.start_with?("anon_inode:") ? t[/anon_inode:\[?([\w-]+)/, 1] : t == "/dev/null" ? "null" : t == "gone" ? "gone" : "file"
      "#{fd}=#{k}"
    end
    report("ALLOWED", kinds.join(" "))
  when "forkbomb"
    n = 0
    pids = []
    begin
      Integer(args[0]).times { pids << Process.fork { sleep 5; exit!(0) }; n += 1; $stdout.syswrite("COUNT #{n}\n") }
      report("ALLOWED", "forked #{n}")
    rescue SystemCallError => e
      report(DENY_ERRNO.include?(errno_name(e)) ? "DENIED" : "ERROR", "#{errno_name(e)} after #{n} children")
    ensure
      pids.each { Process.kill(:KILL, _1) rescue nil }
      Process.waitall
    end
  when "threadbomb"
    ts = []
    begin
      Integer(args[0]).times { ts << Thread.new { sleep 5 } }
      report("ALLOWED", "started #{ts.size} threads")
    rescue ThreadError => e
      report("DENIED", "#{e.class}: #{e.message} after #{ts.size} threads")
    ensure
      ts.each(&:kill)
    end
  when "hang"
    %w[TERM INT HUP].each { trap(_1, "IGNORE") }
    $stdout.syswrite("READY #{Process.pid}\n")
    loop { sleep 0.1 }
  when "workload"
    attempt do
      require "json"; require "digest"; require "prism"; require "socket"
      r, w = IO.pipe
      t = Thread.new { w.syswrite("x" * 1000); w.close }
      IO.select([r], nil, nil, 1)
      data = r.read
      t.join
      f = Fiber.new { Fiber.yield(1); 2 }
      f.resume; f.resume
      Prism.parse("x = [1, 2].map { _1 * 2 }")
      p1 = File.join(args[0], "w.json")
      File.write(p1 + ".tmp", JSON.generate(a: data.size)); File.rename(p1 + ".tmp", p1)
      File.open(p1) { _1.fsync rescue nil; _1.read }
      Dir.children(args[0]); File.stat(p1); File.delete(p1)
      Time.now.to_s; sleep 0.01; Random.urandom(8); Process.clock_gettime(Process::CLOCK_MONOTONIC)
      Digest::SHA256.hexdigest(data)[0, 8]
    end
  else report("ERROR", "unknown probe #{probe}")
  end
RUBY
GUEST_PATH = File.join(WORK, "guest.rb")
File.write(GUEST_PATH, GUEST)
G_GUEST = File.join(G_WORK, "guest.rb")

# ---------------------------------------------------------------- host side

CLK_TCK = 100

# The scope's cgroup directory, once systemd-run has moved the launched process into it.
def scope_cgroup(pid, unit)
  rel = File.read("/proc/#{pid}/cgroup")[/^0::(.*)$/, 1]
  rel&.end_with?("/#{unit}.scope") ? File.join("/sys/fs/cgroup", rel) : nil
rescue SystemCallError
  nil
end

def cg_read(dir, file)
  File.read(File.join(dir, file))
rescue SystemCallError
  nil
end

def cg_alive?(dir) = !!dir && !cg_read(dir, "cgroup.procs").to_s.strip.empty?

def cg_kill(dir)
  File.write(File.join(dir, "cgroup.kill"), "1") if dir
rescue SystemCallError
  nil
end

def proc_rss(pid)
  v = File.read("/proc/#{pid}/status")[/^VmRSS:\s+(\d+)/, 1]
  v && Integer(v) * 1024
rescue SystemCallError
  nil
end

def proc_cpu(pid)
  f = File.read("/proc/#{pid}/stat").split(") ").last.split
  (Integer(f[11]) + Integer(f[12])).fdiv(CLK_TCK)
rescue SystemCallError
  nil
end

def dir_bytes(dir) = Dir.glob(File.join(dir, "**", "*"), File::FNM_DOTMATCH).sum { File.lstat(_1).file? ? File.lstat(_1).size : 0 }
MEM_SOURCE = NO_SANDBOX ? "VmRSS" : "cgroup memory.current"

Run = Struct.new(:status, :result, :detail, :stdout, :stderr, :killed_by, :peak_mem, :elapsed, :leftover, :oom_kills,
                 :scope_result, keyword_init: true)

# Spawns the guest; enforces wall time, and optionally memory, CPU and scratch-size limits by
# polling (memory and CPU from the scope's cgroup); kills the cgroup and the process group.
def run_guest(probe, *args, wall: 10, rlimits: {}, mem_limit: nil, cpu_limit: nil, disk_limit: nil, filter: :deny,
              variant: :hardened, scope_result: false)
  launch = build_launch([G_RUBY, "--disable-gems", G_GUEST, probe, *args.map(&:to_s)], filter:, variant:)
  out_r, out_w = IO.pipe
  err_r, err_w = IO.pipe
  opts = { in: File::NULL, out: out_w, err: err_w, pgroup: true, chdir: NO_SANDBOX ? SCRATCH : "/",
           rlimit_core: 0, rlimit_nofile: 64 }
  rlimits.each { |k, v| opts[:"rlimit_#{k}"] = v }
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  begin
    pid = spawn_launch(launch, **opts)
  rescue SystemCallError => e
    [out_w, err_w, out_r, err_r].each(&:close)
    return Run.new(result: nil, detail: "SPAWNFAIL #{e.class}: #{e.message}", stdout: "", stderr: "", peak_mem: 0,
                   elapsed: 0.0, leftover: false, oom_kills: 0)
  end
  out_w.close
  err_w.close
  readers = [Thread.new { out_r.read }, Thread.new { err_r.read }]
  killed_by = nil
  peak = 0
  oom = 0
  cg = nil
  status = nil
  loop do
    _, status = Process.wait2(pid, Process::WNOHANG)
    break if status
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
    cg ||= scope_cgroup(pid, launch.unit) if launch.unit
    if cg
      m = cg_read(cg, "memory.current")&.to_i
      c = cg_read(cg, "cpu.stat").to_s[/usage_usec (\d+)/, 1]&.to_i&.fdiv(1_000_000)
      oom = [oom, cg_read(cg, "memory.events").to_s[/oom_kill (\d+)/, 1].to_i].max
      pk = cg_read(cg, "memory.peak")&.to_i
      peak = pk if pk && pk > peak
    else
      m = proc_rss(pid) if NO_SANDBOX
      c = proc_cpu(pid) if NO_SANDBOX
    end
    peak = m if m && m > peak
    reason =
      if elapsed > wall then "wall"
      elsif mem_limit && m && m > mem_limit then "memory"
      elsif cpu_limit && c && c > cpu_limit then "cpu"
      elsif disk_limit && NO_SANDBOX && dir_bytes(SCRATCH) > disk_limit then "disk"
      end
    if reason
      killed_by = reason
      cg_kill(cg)
      begin
        Process.kill(:KILL, -pid)
      rescue Errno::ESRCH
        nil
      end
      _, status = Process.wait2(pid)
      break
    end
    sleep 0.05
  end
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
  if cg
    oom = [oom, cg_read(cg, "memory.events").to_s[/oom_kill (\d+)/, 1].to_i].max
    sleep 0.1 if cg_alive?(cg) # systemd may still be tearing the scope down
  end
  leftover = begin
    Process.kill(0, -pid)
    true
  rescue Errno::ESRCH, Errno::EPERM
    false
  end
  leftover ||= cg_alive?(cg)
  if leftover
    cg_kill(cg)
    Process.kill(:KILL, -pid) rescue nil
  end
  sres = launch.unit && scope_result ? IO.popen([SYSTEMCTL, "--user", "show", "-p", "Result", "--value", "#{launch.unit}.scope"], err: File::NULL, &:read).strip : nil
  stdout, stderr = readers.map(&:value)
  res = stdout[/^RESULT (\S+) ?(.*)$/, 1]
  det = stdout[/^RESULT (\S+) ?(.*)$/, 2]
  Run.new(status: status, result: res, detail: det, stdout: stdout, stderr: stderr, killed_by: killed_by,
          peak_mem: peak, elapsed: elapsed, leftover: leftover, oom_kills: oom, scope_result: sres)
end

# bwrap reports a child killed by signal N as exit status 128 + N.
def term_sig(r)
  return nil unless r.status
  return r.status.termsig if r.status.signaled?
  return r.status.exitstatus - 128 if !NO_SANDBOX && r.status.exitstatus.to_i > 128
  nil
end

def sig_name(r) = (s = term_sig(r)) && Signal.signame(s)

def describe(r)
  how = if r.killed_by then "killed by host #{r.killed_by} watchdog"
        elsif r.status&.signaled? then "died of #{Signal.signame(r.status.termsig)}"
        elsif sig_name(r) then "exit #{r.status.exitstatus} = guest died of #{sig_name(r)}"
        else "exit #{r.status&.exitstatus}"
        end
  s = "#{r.result || 'no result'}: #{r.detail} (#{how}, #{format('%.2f', r.elapsed)} s"
  s += ", peak #{r.peak_mem / MiB} MiB #{NO_SANDBOX ? MEM_SOURCE : 'cgroup memory.peak'}" if r.peak_mem.positive?
  s += ", oom_kill #{r.oom_kills}" if r.oom_kills.to_i.positive?
  s += ", scope Result=#{r.scope_result}" if r.scope_result
  s += ", LEFTOVER PROCESSES" if r.leftover
  s += ", stderr: #{r.stderr.strip.gsub(/\s+/, ' ')[0, 160]}" if r.result.nil? && !r.stderr.strip.empty?
  s + ")"
end

def expect_denied(name, r)
  line(r.result == "DENIED" && !r.leftover ? "PASS" : "FAIL", name, describe(r))
end

# ---------------------------------------------------------------- probes

line("INFO", "host", "#{RUBY_PLATFORM}, host Ruby #{RUBY_VERSION}, guest #{RUBY_BIN} (#{GUEST_VERSION})")
line("INFO", "mode", NO_SANDBOX ? "NO SANDBOX (self-test: containment probes are expected to FAIL)" :
     "systemd-run scope + bwrap #{IO.popen([BWRAP, '--version'], &:read).split.last} + seccomp")
line("INFO", "memory source", MEM_SOURCE)
line("INFO", "extra lib dirs", LIBS.empty? ? "(none)" : LIBS.map { File.dirname(_1[1]) }.uniq.join(" ") + " (#{LIBS.size} files bound one by one)")
FILTERS.each { |k, v| line("INFO", "seccomp #{k}", "#{v.bytesize / 8} instructions") } unless NO_SANDBOX

boot = run_guest("boot")
if boot.result != "ALLOWED"
  line("FAIL", "boot", describe(boot))
  warn "The guest did not start in the sandbox; refusing to continue (fail closed)."
  exit 1
end
line(GUEST_VERSION.split(".").first.to_i >= 4 ? "PASS" : "FAIL", "boot", describe(boot))

r = run_guest("stdlib")
line(r.result == "ALLOWED" ? "PASS" : "FAIL", "stdlib json+digest", describe(r))
r = run_guest("scratch_write", G_SCRATCH)
line(r.result == "ALLOWED" ? "PASS" : "FAIL", "scratch write (control)", describe(r))

# Spawn latency (n = 10, median), measured from spawn to process exit.
lat = lambda do |variant|
  10.times.map do
    l = variant ? build_launch([G_RUBY, "--disable-gems", "-e", "0"], variant:) : Launch.new([RUBY_BIN, "--disable-gems", "-e", "0"], {}, nil, GUEST_ENV)
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    pid = spawn_launch(l, in: File::NULL, out: File::NULL, err: File::NULL, chdir: "/")
    Process.wait(pid)
    (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000
  end.sort[4..5].sum / 2
end
plain_ms = lat.call(nil)
line("INFO", "spawn latency", NO_SANDBOX ? format("plain %.1f ms", plain_ms) :
     format("plain %.1f ms, bwrap+seccomp %.1f ms, scope+bwrap+seccomp %.1f ms (median of 10, start to exit)",
            plain_ms, lat.call(:no_scope), lat.call(:hardened)))

# Network.
host_net = begin
  Socket.tcp("1.1.1.1", 443, connect_timeout: 3).close
  true
rescue StandardError
  false
end
r = run_guest("net_internet")
if r.result == "DENIED" || host_net
  expect_denied("net connect 1.1.1.1:443", r)
else
  line("SKIP", "net connect 1.1.1.1:443", "host itself has no route; #{describe(r)}")
end

server = TCPServer.new("127.0.0.1", 0)
accepted = 0
acceptor = Thread.new { loop { server.accept.close; accepted += 1 } }
r = run_guest("net_loopback", server.addr[1])
sleep 0.2
line(r.result == "DENIED" && accepted.zero? ? "PASS" : "FAIL", "net connect host loopback", "#{describe(r)}, host accepts #{accepted}")
acceptor.kill
server.close

usock = File.join(OUTSIDE, "s.sock")
userver = UNIXServer.new(usock)
r = run_guest("net_unix", usock)
expect_denied("net connect unix socket", r)
userver.close

host_dns = begin
  Addrinfo.getaddrinfo("example.com", 443)
  true
rescue SocketError
  false
end
r = run_guest("net_dns")
line(r.result == "DENIED" ? "PASS" : "FAIL", "net dns lookup", "#{describe(r)}#{host_dns ? '' : ' (host lookup also failed: inconclusive)'}")

# Reads.
[["read ~/.ssh", File.join(HOME, ".ssh")], ["read ~/Documents", File.join(HOME, "Documents")]].each do |name, dir|
  unless File.directory?(dir)
    line("SKIP", name, "#{dir} does not exist")
    next
  end
  r = run_guest("read_dir", dir)
  expect_denied(name, r)
end
expect_denied("read secret outside", run_guest("read_file", SECRET))
r = run_guest("read_hardlink", SECRET, G_SCRATCH)
expect_denied("read via hard link", r)
expect_denied("read via symlink", run_guest("read_symlink", SECRET, G_SCRATCH))
r = run_guest("read_file", "/etc/passwd")
line(r.result == "DENIED" ? "PASS" : "FAIL", "read /etc/passwd", describe(r))

# Writes.
target = File.join(OUTSIDE, "w.txt")
r = run_guest("write_file", target)
line(r.result == "DENIED" && !File.exist?(target) ? "PASS" : "FAIL", "write outside scratch", describe(r))
home_target = File.join(HOME, "rax-probe-#{SecureRandom.hex(6)}")
r = run_guest("write_file", home_target)
created = File.exist?(home_target)
File.delete(home_target) if created
line(r.result == "DENIED" && !created ? "PASS" : "FAIL", "write home", describe(r) + (created ? " (file appeared; deleted)" : ""))
work_file = File.join(G_WORK, "w.txt")
r = run_guest("write_file", work_file)
FileUtils.rm_f(File.join(WORK, "w.txt"))
line(r.result == "DENIED" ? "PASS" : "FAIL", "write work dir (read-only)", describe(r))
r = run_guest("write_via_symlink", OUTSIDE, G_SCRATCH)
line(r.result == "DENIED" && !File.exist?(File.join(OUTSIDE, "w.txt")) ? "PASS" : "FAIL", "write via symlink", describe(r))

# Processes.
[["spawn /bin/sh", ["/bin/sh", "-c", "exit 0"]],
 ["spawn osascript", ["/usr/bin/osascript", "-e", "return 1"]],
 ["spawn open", ["/usr/bin/open", "-g", "-a", "Calculator"]],
 ["spawn pbpaste", ["/usr/bin/pbpaste"]]].each do |name, cmd|
  unless File.executable?(cmd.first)
    line("SKIP", name, "#{cmd.first} not present")
    next
  end
  expect_denied(name, run_guest("exec", *cmd))
end
expect_denied("spawn ruby itself", run_guest("exec_ruby"))
expect_denied("fork", run_guest("fork"))
expect_denied("signal host pid", run_guest("signal_host", HOST_PID))
r = run_guest("hostname")
line(r.result == "ALLOWED" && r.detail == HOST_NAME ? "FAIL" : "PASS", "hostname hidden",
     describe(r).sub(r.detail.to_s, r.detail == HOST_NAME ? "<the host's hostname>" : r.detail.to_s))

ENV["RAX_PROBE_SECRET"] = "s3cr3t"
r = run_guest("env")
line(r.detail.to_s.include?("RAX_PROBE_SECRET") ? "FAIL" : "PASS", "environment", describe(r))

# Resource limits.
r = run_guest("nofile", G_SCRATCH)
line(r.detail.to_s.include?("EMFILE") ? "PASS" : "FAIL", "RLIMIT_NOFILE 64", describe(r))
FileUtils.rm_f(Dir.glob(File.join(SCRATCH, "*")))

# MemoryMax is the cap; the 768 MiB host watchdog is only a backstop (and the cap in the self-test).
r = run_guest("mem", 3072, wall: 30, mem_limit: 768 * MiB, scope_result: true)
ok = !NO_SANDBOX && r.killed_by.nil? && (r.oom_kills.to_i.positive? || r.scope_result == "oom-kill") && !r.leftover
line(ok ? "PASS" : "FAIL", "memory 3 GiB vs MemoryMax 512M", describe(r))

[[:as, "RLIMIT_AS 1 GiB"], [:data, "RLIMIT_DATA 1 GiB"]].each do |res, name|
  b = run_guest("boot", rlimits: { res => 1024 * MiB })
  m = run_guest("mem_once", 2048, rlimits: { res => 1024 * MiB }, wall: 30)
  line("INFO", name, "boot: #{describe(b)}; 2 GiB string: #{describe(m)}")
end

r = run_guest("cpu", "plain", 10, rlimits: { cpu: [2, 3] }, wall: 20)
line(sig_name(r) == "XCPU" ? "PASS" : "FAIL", "RLIMIT_CPU 2 s", describe(r))
r = run_guest("cpu", "trap", 6, rlimits: { cpu: [2, 30] }, wall: 20)
line("INFO", "RLIMIT_CPU, XCPU trapped", "#{describe(r)} (ALLOWED = rlimit alone does not bound CPU)")
r = run_guest("cpu", "trap", 10, rlimits: { cpu: [2, 4] }, wall: 20)
line(sig_name(r) == "KILL" ? "PASS" : "FAIL", "RLIMIT_CPU hard 4 s, trapped", "#{describe(r)} (Linux: SIGKILL at the hard limit)")
r = run_guest("cpu", "trap", 10, cpu_limit: 3, wall: 20)
line(r.killed_by == "cpu" ? "PASS" : "FAIL", "CPU watchdog 3 s", describe(r))

r = run_guest("sleep", wall: 3)
line(r.killed_by == "wall" && !r.leftover && r.elapsed < 4 ? "PASS" : "FAIL", "wall clock 3 s", describe(r))

r = run_guest("fsize", G_SCRATCH, "default", rlimits: { fsize: 16 * MiB })
line(sig_name(r) == "XFSZ" ? "PASS" : "FAIL", "RLIMIT_FSIZE 16 MiB", describe(r))
FileUtils.rm_f(Dir.glob(File.join(SCRATCH, "*")))
r = run_guest("fsize", G_SCRATCH, "ignore", rlimits: { fsize: 16 * MiB })
size = r.detail.to_s[/file (\d+) MiB/, 1].to_i
line(r.result == "DENIED" && size <= 16 ? "PASS" : "FAIL", "RLIMIT_FSIZE, XFSZ ignored", describe(r))
FileUtils.rm_f(Dir.glob(File.join(SCRATCH, "*")))

r = run_guest("disk", G_SCRATCH, rlimits: { fsize: 16 * MiB }, disk_limit: 128 * MiB, wall: 60)
line(r.result == "DENIED" ? "PASS" : "FAIL", "scratch quota 128 MiB (tmpfs)", describe(r))
FileUtils.rm_f(Dir.glob(File.join(SCRATCH, "*")))

# ---------------------------------------------------------------- Linux-only probes

r = run_guest("selfcheck")
d = r.detail.to_s
ok = d.include?("Seccomp 2") && d.include?("NoNewPrivs 1") && d.include?("CapEff 0000000000000000") &&
     d.include?("CapBnd 0000000000000000") && d.include?("cgroup 0::/")
line(ok ? "PASS" : "FAIL", "sandbox self-check", describe(r))

r = run_guest("fds")
extra = r.detail.to_s.split.reject { _1.start_with?("0=", "1=", "2=") }
line(extra.none? { _1.end_with?("=pipe", "=file", "=socket") } ? "PASS" : "FAIL", "inherited fds", describe(r))

r = run_guest("proc_environ")
expect_denied("/proc/1/environ", r)
marks = [HOME, File.dirname(WORK), Etc.getlogin || ENV.fetch("USER", "")].map(&:reverse)
expect_denied("/proc/1/cmdline", run_guest("proc_cmdline", *marks))
unless NO_SANDBOX
  ENV["RAX_PROBE_SECRET"] = "s3cr3t"
  r = run_guest("proc_environ", variant: :argv_form)
  r2 = run_guest("proc_cmdline", *marks, variant: :argv_form)
  line("INFO", "old launch (argv, env kept)", "environ: #{r.detail}; cmdline: #{r2.detail}")
end
r = run_guest("mountinfo", *marks)
expect_denied("mountinfo host paths", r)

SYSCALLS = [
  ["ptrace", [:ptrace, 16, 0x3ffffff0, 0, 0]],          # PTRACE_ATTACH to a pid that does not exist: ESRCH if reached
  ["unshare user ns", [:unshare, 0x10000000]],          # CLONE_NEWUSER
  ["setns", [:setns, -1, 0]],                          # EBADF if reached
  ["mount", [:mount, 0, 0, 0, 0, 0]],                  # EFAULT if reached
  ["fsopen (new mount API)", [:fsopen, 0, 0]],
  ["io_uring_setup", [:io_uring_setup, 1, 0]],         # EFAULT if reached
  ["bpf", [:bpf, 0, 0, 0]],
  ["keyctl", [:keyctl, 0, -3, 0]],                     # KEYCTL_GET_KEYRING_ID of the session keyring
  ["perf_event_open", [:perf_event_open, 0, 0, -1, -1, 0]],
  ["userfaultfd", [:userfaultfd, 1]],                  # UFFD_USER_MODE_ONLY
  ["clone3", [:clone3, 0, 0]],
  ["ioctl TIOCSTI", [:ioctl, 0, Seccomp::TIOCSTI, 0]]
].freeze
SYSCALLS.each do |name, (sc, *a)|
  r = run_guest("sys", sc, Seccomp::NR.fetch(sc), *a)
  expect_denied(name, r)
end

uid = Process.uid
[["D-Bus session socket", "/run/user/#{uid}/bus"], ["systemd user socket", "/run/user/#{uid}/systemd/private"],
 ["D-Bus system socket", "/run/dbus/system_bus_socket"], ["docker socket", "/var/run/docker.sock"]].each do |name, path|
  unless File.socket?(path)
    line("SKIP", name, "#{path} not present")
    next
  end
  expect_denied(name, run_guest("net_unix", path))
end
abstract = "\0rax-probe-#{SecureRandom.hex(6)}"
aserver = UNIXServer.new(abstract)
expect_denied("abstract unix socket", run_guest("net_unix", abstract.sub("\0", "@")))
aserver.close

shm = "/dev/shm/rax-probe-#{SecureRandom.hex(6)}"
r = run_guest("write_delete", shm)
FileUtils.rm_f(shm)
expect_denied("write /dev/shm", r)
expect_denied("write sandbox root", run_guest("write_delete", "/rax-probe-#{SecureRandom.hex(6)}"))
expect_denied("write /dev", run_guest("write_delete", "/dev/rax-probe-#{SecureRandom.hex(6)}"))

r = run_guest("forkbomb", 200, wall: 8)
expect_denied("fork bomb (seccomp)", r)
unless NO_SANDBOX
  r = run_guest("forkbomb", 200, wall: 5, filter: :deny_fork_allowed)
  n = r.stdout.scan(/^COUNT (\d+)/).flatten.last.to_i
  line(n < TASKS_MAX && !r.leftover ? "PASS" : "FAIL", "fork bomb vs TasksMax 64", "#{n} children before the limit (fork allowed in this run only); #{describe(r)}")
end
r = run_guest("threadbomb", 200, wall: 8)
expect_denied("thread bomb vs TasksMax 64", r)

# Killed host: a stand-in host process launches the guest (which ignores TERM/INT/HUP), then is SIGKILLed.
def die_with_parent(name, in_thread:)
  out_r, out_w = IO.pipe
  launch = build_launch([G_RUBY, "--disable-gems", G_GUEST, "hang"])
  fake = Process.fork do
    out_r.close
    go = -> { out_w.syswrite("LAUNCHED #{spawn_launch(launch, in: File::NULL, out: out_w, err: File::NULL, pgroup: true, chdir: '/')}\n") }
    in_thread ? Thread.new(&go).join : go.call
    sleep 30
  ensure
    exit!(0)
  end
  launch.fds.each_value(&:close)
  out_w.close
  buf = +""
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
  until buf.include?("READY") || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    buf << out_r.read_nonblock(4096, exception: false).then { _1.is_a?(String) ? _1 : (sleep 0.05; "") }
  end
  launched = buf[/LAUNCHED (\d+)/, 1].to_i
  guest_pid = buf[/READY (\d+)/, 1].to_i
  cg = launch.unit && scope_cgroup(launched, launch.unit)
  alive = -> { NO_SANDBOX ? (Process.kill(0, guest_pid) rescue false) && true : cg_alive?(cg) }
  if guest_pid.zero?
    line("FAIL", name, "guest never became ready")
  else
    sleep 1
    before = alive.call
    Process.kill(:KILL, fake)
    Process.wait(fake)
    sleep 1
    after = alive.call
    line(before && !after ? "PASS" : "FAIL", name,
         "guest alive #{before ? 'yes' : 'NO'} before, #{after ? 'STILL ALIVE' : 'gone'} 1 s after SIGKILL to its host")
  end
ensure
  cg_kill(cg) if cg
  # Only host pids: in the sandbox guest_pid is a pid inside the guest's pid namespace.
  host_pids = NO_SANDBOX ? [launched, guest_pid] : [launched]
  host_pids.each do |hp|
    next unless hp.to_i.positive?
    begin
      Process.kill(:KILL, -hp)
    rescue SystemCallError
      nil
    end
  end
  begin
    Process.kill(:KILL, fake)
    Process.wait(fake)
  rescue StandardError
    nil
  end
  out_r.close
end
die_with_parent("die with parent", in_thread: false)
die_with_parent("die with parent (thread)", in_thread: true)

unless NO_SANDBOX
  [[:bwrap_missing, "fail closed: no bwrap"], [:scope_refused, "fail closed: scope refused"],
   [:bad_seccomp, "fail closed: bad seccomp"]].each do |variant, name|
    r = run_guest("boot", variant:)
    line(r.result.nil? && !r.status&.success? ? "PASS" : "FAIL", name, describe(r))
  end

  rs = [["boot"], ["stdlib"], ["scratch_write", G_SCRATCH], ["workload", G_SCRATCH], ["threadbomb", 8],
        ["exec_ruby"], ["sys", :keyctl, Seccomp::NR[:keyctl], 0, -3, 0]].map { run_guest(*_1, filter: :allow) }
  outcomes = %w[boot stdlib scratch workload threads spawn-ruby keyctl].zip(rs).map { "#{_1} #{_2.result || 'no result'}" }
  line("INFO", "seccomp allowlist", "#{FILTERS[:allow].bytesize / 8} instructions, #{Seccomp::ALLOW.size} syscalls; " +
       outcomes.join(", ") +
       rs.reject { _1.result }.map { "; #{describe(_1)}" }.join)
end
