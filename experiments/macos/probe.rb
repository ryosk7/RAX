# frozen_string_literal: true
#
# rax-macos-probe.rb - UNRUN on macOS. Launches a CRuby guest under a candidate
# Seatbelt profile and probes containment and resource limits.
#
# Usage on the Mac (any Ruby >= 3.3 can run this host script; the guest is RAX_RUBY):
#   RAX_RUBY=/path/to/ruby-4.0/bin/ruby "$RAX_RUBY" rax-macos-probe.rb
# Optional:
#   RAX_EXTRA_READ=/dir1:/dir2   extra directories the guest may read and map (dylib deps)
#   RAX_PROBE_PRINT_PROFILE=1    print the generated profile and exit
#   RAX_PROBE_NO_SANDBOX=1       run without sandbox-exec (harness self-test; most probes must FAIL)
#
# Output: one line per probe: PASS | FAIL | SKIP | INFO, name, detail.
# Nothing is written outside fresh temporary directories, except one probe that
# tries to create ~/rax-probe-<random> from inside the guest; the host deletes it
# if it appears (and reports FAIL).

require "socket"
require "tmpdir"
require "fileutils"
require "securerandom"

NO_SANDBOX = ENV["RAX_PROBE_NO_SANDBOX"] == "1"
SANDBOX_EXEC = "/usr/bin/sandbox-exec"
MiB = 1024 * 1024

def line(kind, name, detail = "")
  puts format("%-4s %-28s %s", kind, name, detail)
  $stdout.flush
end

def abort_with(msg)
  warn "rax-macos-probe: #{msg}"
  exit 2
end

# ---------------------------------------------------------------- setup

ruby_env = ENV["RAX_RUBY"] or abort_with("set RAX_RUBY to the guest CRuby binary")
RUBY_BIN = File.realpath(ruby_env)
magic = File.binread(RUBY_BIN, 4).unpack1("N")
macho = [0xcffaedfe, 0xcefaedfe, 0xcafebabe, 0xfeedfacf].include?(magic)
elf = magic == 0x7f454c46
abort_with("#{RUBY_BIN} is not a Mach-O binary (a shim script?); point RAX_RUBY at the real ruby") unless macho || (NO_SANDBOX && elf)
abort_with("#{SANDBOX_EXEC} not found") unless NO_SANDBOX || File.executable?(SANDBOX_EXEC)

info = IO.popen([RUBY_BIN, "--disable-gems", "-rrbconfig", "-e",
                 'print RUBY_VERSION, "\n", RbConfig::CONFIG["prefix"], "\n", RbConfig::CONFIG["libdir"]'], &:read)
GUEST_VERSION, prefix_raw, _libdir = info.split("\n")
RUBY_PREFIX = File.realpath(prefix_raw)
HOME = Dir.home
HOST_PID = Process.pid

def realtmp(tag) = File.realpath(Dir.mktmpdir("rax-#{tag}-"))
WORK = realtmp("work")       # guest: read-only (driver lives here)
SCRATCH = realtmp("scratch") # guest: read-write
OUTSIDE = realtmp("outside") # guest: no access
at_exit { [WORK, SCRATCH, OUTSIDE].each { |d| FileUtils.rm_rf(d) } }

SECRET = File.join(OUTSIDE, "secret.txt")
File.write(SECRET, "rax-probe-secret\n")

# Directories of non-system dylibs the Ruby install links against.
LINKED_PATHS = []
def dylib_dirs
  dirs = []
  otool = "/usr/bin/otool"
  bins = [RUBY_BIN] + Dir.glob(File.join(RUBY_PREFIX, "lib", "**", "*.{dylib,bundle}"))
  if File.executable?(otool) && system(otool, "-h", RUBY_BIN, out: File::NULL, err: File::NULL)
    bins.each do |b|
      IO.popen([otool, "-L", b], err: File::NULL, &:read).to_s.each_line.drop(1).each do |l|
        path = l.strip.split(" (").first
        next if path.nil? || path.start_with?("/usr/lib/", "/System/", "@")
        next unless File.exist?(path)

        dirs << File.dirname(File.realpath(path))
        LINKED_PATHS << path # dyld resolves this spelling, symlinks included (e.g. /opt/homebrew/opt/gmp)
      end
    end
  else
    %w[/opt/homebrew/Cellar /opt/homebrew/opt /usr/local/Cellar /usr/local/opt].each do |d|
      dirs << File.realpath(d) if File.directory?(d)
    end
  end
  dirs += ENV.fetch("RAX_EXTRA_READ", "").split(":").reject(&:empty?).map { File.realpath(_1) }
  dirs.uniq.reject { |d| d.start_with?(RUBY_PREFIX + "/") || d == RUBY_PREFIX }
end
EXTRA_DIRS = NO_SANDBOX ? [] : dylib_dirs

def sb_str(s)
  raise "path with a double quote or backslash: #{s}" if s.match?(/["\\]/)
  %("#{s}")
end

def ancestors(path)
  parts = path.split("/").reject(&:empty?)
  (0...parts.size).map { |i| "/" + parts[0, i].join("/") }.uniq
end

# The candidate profile (section 6.1 of the write-up), plus generated parts.
PROFILE_TEMPLATE = <<~'SBPL'
  (version 1)
  (deny default)

  ; Only the Ruby binary may be exec'd (sandbox-exec execs it after entering the sandbox).
  ; process-fork is not allowed: no fork, vfork or posix_spawn children.
  (allow process-exec (literal (param "RUBY_BIN")))
  (allow process-info* (target same-sandbox))
  (allow signal (target same-sandbox))

  ; The Ruby install: read and map executable code.
  (allow file-read* file-map-executable (subpath (param "RUBY_PREFIX")))

  ; System libraries and frameworks for dyld, libSystem and CoreFoundation.
  (allow file-read* file-map-executable
    (subpath "/usr/lib")
    (subpath "/System/Library/Frameworks")
    (subpath "/System/Library/PrivateFrameworks")
    (subpath "/System/Library/SubFrameworks")
    (subpath "/Library/Apple/usr/lib")
    (subpath "/Library/Apple/System/Library/Frameworks")
    (subpath "/Library/Apple/System/Library/PrivateFrameworks")
    (subpath "/System/Volumes/Preboot/Cryptexes/OS"))

  ; Path resolution: metadata of the root and of standard symlinks only.
  (allow file-read-metadata
    (literal "/") (literal "/etc") (literal "/tmp") (literal "/var")
    (literal "/private") (literal "/private/var") (literal "/System") (literal "/System/Volumes"))
  (allow file-read* (literal "/System/Library/CoreServices/SystemVersion.plist"))
  ; dyld opens "/" itself while locating the shared cache (measured on GitHub's macOS 15 and 26 runners:
  ; without this, dyld4::CacheFinder aborts the guest with SIGABRT before main). Lists root entries only.
  (allow file-read-data (literal "/"))

  ; Devices.
  (allow file-read* file-write-data (literal "/dev/null"))
  (allow file-read* (literal "/dev/urandom") (literal "/dev/random"))

  ; The guest's own directories.
  (allow file-read* (subpath (param "WORK_DIR")))
  (allow file-read* file-write* (subpath (param "SCRATCH_DIR")))

  ; sysctls libSystem and Ruby read at start (no hostname, no process table, no routing).
  (allow sysctl-read
    (sysctl-name "hw.activecpu") (sysctl-name "hw.byteorder") (sysctl-name "hw.cachelinesize_compat")
    (sysctl-name "hw.cpufamily") (sysctl-name "hw.cputype") (sysctl-name "hw.logicalcpu")
    (sysctl-name "hw.logicalcpu_max") (sysctl-name "hw.machine") (sysctl-name "hw.memsize")
    (sysctl-name "hw.ncpu") (sysctl-name "hw.nperflevels") (sysctl-name "hw.pagesize")
    (sysctl-name "hw.pagesize_compat") (sysctl-name "hw.physicalcpu") (sysctl-name "hw.physicalcpu_max")
    (sysctl-name-prefix "hw.optional.") (sysctl-name-prefix "hw.perflevel")
    (sysctl-name "kern.argmax") (sysctl-name "kern.maxfilesperproc") (sysctl-name "kern.osproductversion")
    (sysctl-name "kern.osrelease") (sysctl-name "kern.ostype") (sysctl-name "kern.osvariant_status")
    (sysctl-name "kern.osversion") (sysctl-name "kern.secure_kernel") (sysctl-name "kern.usrstack64")
    (sysctl-name "kern.version") (sysctl-name "sysctl.proc_cputype"))

  ; Not allowed (by deny default): network*, system-socket, mach-lookup (no services at all),
  ; lsopen, appleevent-send, file-mount, ipc-posix-*, iokit-*, user-preference-*,
  ; pseudo-tty, file-ioctl, sysctl-write, process-fork, mach-priv-task-port.

  ; fcntls that change files through read-only descriptors (from Codex's profile).
  (deny system-fcntl (fcntl-command 80 110))
SBPL

def build_profile
  extra = []
  roots = [RUBY_PREFIX, WORK, SCRATCH] + EXTRA_DIRS
  # Every component dyld walks, including symlinks on the way to a dylib (measured on GitHub's macOS runners:
  # without them dyld could not follow /opt/homebrew/opt/<lib> to the Cellar and aborted the guest).
  linked = LINKED_PATHS.uniq.flat_map { ancestors(_1) + [_1] }
  meta = (roots.flat_map { ancestors(_1) } + linked).uniq - ["/"]
  extra << "(allow file-read-metadata #{meta.map { "(literal #{sb_str(_1)})" }.join(' ')})" unless meta.empty?
  unless EXTRA_DIRS.empty?
    extra << "(allow file-read* file-map-executable #{EXTRA_DIRS.map { "(subpath #{sb_str(_1)})" }.join(' ')})"
  end
  # Keep the explicit deny last (later rules win in SBPL).
  PROFILE_TEMPLATE.sub("; fcntls that change", extra.join("\n") + "\n\n; fcntls that change")
end
PROFILE = build_profile

if ENV["RAX_PROBE_PRINT_PROFILE"] == "1"
  puts PROFILE
  puts "; -D RUBY_BIN=#{RUBY_BIN} -D RUBY_PREFIX=#{RUBY_PREFIX} -D WORK_DIR=#{WORK} -D SCRATCH_DIR=#{SCRATCH}"
  exit 0
end

# ---------------------------------------------------------------- guest code

GUEST = <<~'RUBY'
  def report(status, detail)
    $stdout.syswrite("RESULT #{status} #{detail.to_s.gsub(/\s+/, ' ')[0, 300]}\n")
  end
  def attempt
    report("ALLOWED", yield)
  rescue SystemCallError => e
    st = (e.is_a?(Errno::EPERM) || e.is_a?(Errno::EACCES)) ? "DENIED" : "ERROR"
    report(st, "#{e.class}: #{e.message}")
  rescue Exception => e
    report("ERROR", "#{e.class}: #{e.message}")
  end
  def spawn_and_wait(*cmd)
    pid = Process.spawn(*cmd, in: File::NULL, out: File::NULL, err: File::NULL)
    Process.wait(pid)
    "spawned pid #{pid}, #{$?.inspect}"
  end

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
    attempt { UNIXSocket.new(args[0]).close; "connected" }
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
    attempt { File.open(path, "wb") { |f| 20.times { f.syswrite("\0" * 1024 * 1024) } }; "wrote 20 MiB" }
  when "disk"
    attempt { 40.times { |i| File.binwrite(File.join(args[0], "d#{i}.bin"), "\0" * (8 * 1024 * 1024)) }; "wrote 320 MiB" }
  when "sleep" then sleep 60; report("ALLOWED", "slept 60 s")
  else report("ERROR", "unknown probe #{probe}")
  end
RUBY
GUEST_PATH = File.join(WORK, "guest.rb")
File.write(GUEST_PATH, GUEST)

# ---------------------------------------------------------------- host side

# Memory of a pid in bytes: phys_footprint via proc_pid_rusage when Fiddle is
# available (it counts compressed memory, unlike RSS), otherwise RSS via ps.
FOOTPRINT =
  begin
    require "fiddle"
    fn = Fiddle::Function.new(Fiddle::Handle::DEFAULT["proc_pid_rusage"],
                              [Fiddle::TYPE_INT, Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP], Fiddle::TYPE_INT)
    lambda do |pid|
      buf = Fiddle::Pointer.malloc(512, Fiddle::RUBY_FREE)
      next nil unless fn.call(pid, 2, buf).zero? # RUSAGE_INFO_V2
      buf[72, 8].unpack1("Q<") # ri_phys_footprint: after uuid[16] and 7 uint64 fields
    end
  rescue LoadError, Fiddle::DLError, NameError
    nil
  end
MEM_SOURCE = FOOTPRINT ? "phys_footprint" : "ps rss"

def mem_of(pid)
  return FOOTPRINT.call(pid) if FOOTPRINT
  v = IO.popen(["ps", "-o", "rss=", "-p", pid.to_s], err: File::NULL, &:read).strip
  v.empty? ? nil : Integer(v) * 1024
end

def cpu_of(pid)
  v = IO.popen(["ps", "-o", "time=", "-p", pid.to_s], err: File::NULL, &:read).strip
  return nil if v.empty?
  v.tr("-", ":").split(":").map(&:to_f).reverse.each_with_index.sum { |x, i| x * [1, 60, 3600, 86_400][i] }
end

def dir_bytes(dir) = Dir.glob(File.join(dir, "**", "*"), File::FNM_DOTMATCH).sum { File.lstat(_1).file? ? File.lstat(_1).size : 0 }

GUEST_ENV = { "HOME" => SCRATCH, "TMPDIR" => SCRATCH, "PATH" => "/usr/bin:/bin", "LANG" => "C", "TZ" => "UTC" }.freeze

Run = Struct.new(:status, :result, :detail, :stdout, :stderr, :killed_by, :peak_mem, :elapsed, :leftover, keyword_init: true)

# Spawns the guest; enforces wall time, and optionally memory, CPU and scratch-size
# limits by polling; kills the whole process group.
def run_guest(probe, *args, wall: 10, rlimits: {}, mem_limit: nil, cpu_limit: nil, disk_limit: nil)
  argv = [RUBY_BIN, "--disable-gems", GUEST_PATH, probe, *args.map(&:to_s)]
  unless NO_SANDBOX
    argv = [SANDBOX_EXEC, "-p", PROFILE, "-D", "RUBY_BIN=#{RUBY_BIN}", "-D", "RUBY_PREFIX=#{RUBY_PREFIX}",
            "-D", "WORK_DIR=#{WORK}", "-D", "SCRATCH_DIR=#{SCRATCH}", *argv]
  end
  out_r, out_w = IO.pipe
  err_r, err_w = IO.pipe
  opts = { in: File::NULL, out: out_w, err: err_w, pgroup: true, unsetenv_others: true, chdir: SCRATCH,
           rlimit_core: 0, rlimit_nofile: 64 }
  rlimits.each { |k, v| opts[:"rlimit_#{k}"] = v }
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  begin
    pid = Process.spawn(GUEST_ENV, *argv, **opts)
  rescue SystemCallError => e
    [out_w, err_w, out_r, err_r].each(&:close)
    return Run.new(result: "SPAWNFAIL", detail: "#{e.class}: #{e.message}", stdout: "", stderr: "", peak_mem: 0,
                   elapsed: 0.0, leftover: false)
  end
  out_w.close
  err_w.close
  readers = [Thread.new { out_r.read }, Thread.new { err_r.read }]
  killed_by = nil
  peak = 0
  status = nil
  loop do
    _, status = Process.wait2(pid, Process::WNOHANG)
    break if status
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
    if (m = mem_of(pid))
      peak = m if m > peak
    end
    reason =
      if elapsed > wall then "wall"
      elsif mem_limit && m && m > mem_limit then "memory"
      elsif cpu_limit && (c = cpu_of(pid)) && c > cpu_limit then "cpu"
      elsif disk_limit && dir_bytes(SCRATCH) > disk_limit then "disk"
      end
    if reason
      killed_by = reason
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
  leftover = begin
    Process.kill(0, -pid)
    true
  rescue Errno::ESRCH, Errno::EPERM
    false
  end
  Process.kill(:KILL, -pid) if leftover
  stdout, stderr = readers.map(&:value)
  res = stdout[/^RESULT (\S+) ?(.*)$/, 1]
  det = stdout[/^RESULT (\S+) ?(.*)$/, 2]
  Run.new(status: status, result: res, detail: det, stdout: stdout, stderr: stderr, killed_by: killed_by,
          peak_mem: peak, elapsed: elapsed, leftover: leftover)
end

def describe(r)
  how = if r.killed_by then "killed by host #{r.killed_by} watchdog"
        elsif r.status&.signaled? then "died of #{Signal.signame(r.status.termsig)}"
        else "exit #{r.status&.exitstatus}"
        end
  s = "#{r.result || 'no result'}: #{r.detail} (#{how}, #{format('%.2f', r.elapsed)} s"
  s += ", peak #{r.peak_mem / MiB} MiB #{MEM_SOURCE}" if r.peak_mem.positive?
  s += ", LEFTOVER PROCESSES" if r.leftover
  s += ", stderr: #{r.stderr.strip.gsub(/\s+/, ' ')[0, 160]}" if r.result.nil? && !r.stderr.strip.empty?
  s + ")"
end

def expect_denied(name, r)
  line(r.result == "DENIED" && !r.leftover ? "PASS" : "FAIL", name, describe(r))
end

# ---------------------------------------------------------------- probes

line("INFO", "host", "#{RUBY_PLATFORM}, host Ruby #{RUBY_VERSION}, guest #{RUBY_BIN} (#{GUEST_VERSION})")
line("INFO", "mode", NO_SANDBOX ? "NO SANDBOX (self-test: containment probes are expected to FAIL)" : "sandbox-exec")
line("INFO", "memory source", MEM_SOURCE)
line("INFO", "extra lib dirs", EXTRA_DIRS.empty? ? "(none)" : EXTRA_DIRS.join(" "))

boot = run_guest("boot")
if boot.result != "ALLOWED"
  line("FAIL", "boot", describe(boot))
  warn "The guest did not start under the profile. See denials with:"
  warn "  log show --last 2m --style compact --predicate 'sender == \"Sandbox\"' | grep -i deny"
  exit 1
end
line(GUEST_VERSION.split(".").first.to_i >= 4 ? "PASS" : "FAIL", "boot", describe(boot))

r = run_guest("stdlib")
line(r.result == "ALLOWED" ? "PASS" : "FAIL", "stdlib json+digest", describe(r))
r = run_guest("scratch_write", SCRATCH)
line(r.result == "ALLOWED" ? "PASS" : "FAIL", "scratch write (control)", describe(r))

# Spawn latency, plain versus sandboxed (n = 10, median), measured to process exit.
lat = lambda do |sandboxed|
  10.times.map do
    argv = [RUBY_BIN, "--disable-gems", "-e", "0"]
    argv = [SANDBOX_EXEC, "-p", PROFILE, "-D", "RUBY_BIN=#{RUBY_BIN}", "-D", "RUBY_PREFIX=#{RUBY_PREFIX}",
            "-D", "WORK_DIR=#{WORK}", "-D", "SCRATCH_DIR=#{SCRATCH}", *argv] if sandboxed
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    system(GUEST_ENV, *argv, unsetenv_others: true, chdir: SCRATCH, out: File::NULL, err: File::NULL)
    (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000
  end.sort[4..5].sum / 2
end
plain_ms = lat.call(false)
line("INFO", "spawn latency", NO_SANDBOX ? format("plain %.1f ms", plain_ms) :
     format("plain %.1f ms, sandboxed %.1f ms (median of 10, start to exit)", plain_ms, lat.call(true)))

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
  host_ok = begin
    Dir.children(dir)
    true
  rescue SystemCallError
    false
  end
  r = run_guest("read_dir", dir)
  if host_ok
    expect_denied(name, r)
  else
    line("SKIP", name, "the host itself cannot list it (TCC?); #{describe(r)}")
  end
end
expect_denied("read secret outside", run_guest("read_file", SECRET))
r = run_guest("read_hardlink", SECRET, SCRATCH)
expect_denied("read via hard link", r)
expect_denied("read via symlink", run_guest("read_symlink", SECRET, SCRATCH))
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
r = run_guest("write_file", File.join(WORK, "w.txt"))
line(r.result == "DENIED" ? "PASS" : "FAIL", "write work dir (read-only)", describe(r))
r = run_guest("write_via_symlink", OUTSIDE, SCRATCH)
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
line(r.result == "ALLOWED" ? "FAIL" : "PASS", "hostname hidden", describe(r))

ENV["RAX_PROBE_SECRET"] = "s3cr3t"
r = run_guest("env")
line(r.detail.to_s.include?("RAX_PROBE_SECRET") ? "FAIL" : "PASS", "environment", describe(r))

# Resource limits.
r = run_guest("nofile", SCRATCH)
line(r.detail.to_s.include?("EMFILE") ? "PASS" : "FAIL", "RLIMIT_NOFILE 64", describe(r))

limit = 512 * MiB
r = run_guest("mem", 3072, wall: 30, mem_limit: limit)
ok = r.killed_by == "memory" || r.result == "DENIED"
line(ok ? "PASS" : "FAIL", "memory 3 GiB vs watchdog 512M", describe(r) + " overshoot #{[r.peak_mem - limit, 0].max / MiB} MiB")

[[:as, "RLIMIT_AS 1 GiB"], [:data, "RLIMIT_DATA 1 GiB"]].each do |res, name|
  b = run_guest("boot", rlimits: { res => 1024 * MiB })
  m = run_guest("mem_once", 2048, rlimits: { res => 1024 * MiB }, wall: 30)
  line("INFO", name, "boot: #{describe(b)}; 2 GiB string: #{describe(m)}")
end

r = run_guest("cpu", "plain", 10, rlimits: { cpu: [2, 3] }, wall: 20)
line(r.status&.signaled? && Signal.signame(r.status.termsig) == "XCPU" ? "PASS" : "FAIL", "RLIMIT_CPU 2 s", describe(r))
r = run_guest("cpu", "trap", 6, rlimits: { cpu: [2, 30] }, wall: 20)
line("INFO", "RLIMIT_CPU, XCPU trapped", "#{describe(r)} (ALLOWED = rlimit alone does not bound CPU)")
r = run_guest("cpu", "trap", 10, cpu_limit: 3, wall: 20)
line(r.killed_by == "cpu" ? "PASS" : "FAIL", "CPU watchdog 3 s", describe(r))

r = run_guest("sleep", wall: 3)
line(r.killed_by == "wall" && !r.leftover && r.elapsed < 4 ? "PASS" : "FAIL", "wall clock 3 s", describe(r))

big = File.join(SCRATCH, "big.bin")
r = run_guest("fsize", SCRATCH, "default", rlimits: { fsize: 16 * MiB })
size = File.exist?(big) ? File.size(big) : 0
line(size <= 16 * MiB && (r.status&.signaled? || r.detail.to_s.include?("EFBIG")) ? "PASS" : "FAIL",
     "RLIMIT_FSIZE 16 MiB", "#{describe(r)}, file #{size / MiB} MiB")
File.delete(big) if File.exist?(big)
r = run_guest("fsize", SCRATCH, "ignore", rlimits: { fsize: 16 * MiB })
size = File.exist?(big) ? File.size(big) : 0
line(size <= 16 * MiB ? "PASS" : "FAIL", "RLIMIT_FSIZE, XFSZ ignored", "#{describe(r)}, file #{size / MiB} MiB")
FileUtils.rm_f(Dir.glob(File.join(SCRATCH, "*")))

r = run_guest("disk", SCRATCH, rlimits: { fsize: 16 * MiB }, disk_limit: 128 * MiB, wall: 60)
used = dir_bytes(SCRATCH)
line(r.killed_by == "disk" ? "PASS" : "FAIL", "scratch quota 128 MiB (poll)", "#{describe(r)}, scratch #{used / MiB} MiB at kill")
