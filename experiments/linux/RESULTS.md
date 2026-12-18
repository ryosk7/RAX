# Linux guest containment probe: results

The Linux counterpart of `experiments/macos/probe.rb` (design and threat list:
`docs/research/macos-guest-containment.md`). Run on 2026-12-18. Labels:

- **[measured]**: printed by `experiments/linux/probe.rb` in the runs below, or by the command named next to it.
- **[inference]**: reasoning, not checked.

## Host

Ubuntu 24.04.3 LTS, Linux 6.14.0-37-generic x86_64, cgroup v2 (`cpu`, `memory` and `pids` controllers delegated),
systemd 255 with a running user instance, bubblewrap 0.9.0, unprivileged user namespaces allowed
(`kernel.apparmor_restrict_unprivileged_userns = 0`), `kernel.unprivileged_bpf_disabled = 2`,
`kernel.yama.ptrace_scope = 1`, kernel audit not running. Host and guest Ruby: CRuby 4.0.10 (`x86_64-linux`),
no JIT. Single machine; timings are medians of 10 within one run.

## Commands

```sh
cd <repository root>
R=~/.local/share/rv/rubies/ruby-4.0.10/bin/ruby
export TMPDIR=<a scratch directory>        # the probe's temporary directories go here

RAX_RUBY=$R $R experiments/linux/probe.rb                         # run 1
RAX_RUBY=$R $R experiments/linux/probe.rb                         # run 2
RAX_RUBY=$R RAX_PROBE_NO_SANDBOX=1 $R experiments/linux/probe.rb  # self-test, sandbox disabled
RAX_RUBY=$R RAX_PROBE_PRINT_LAUNCH=1 $R experiments/linux/probe.rb # prints bwrap options and filter sizes
```

The outputs below are verbatim except for two path substitutions: the home directory is written `~` and the
scratch directory `$TMPDIR`.

## The launch

```
systemd-run --user --scope --quiet --unit rax-probe-<hex> -p MemoryMax=536870912 -p MemorySwapMax=0 -p TasksMax=64 --
  env -i bwrap --args 9 -- /opt/ruby/bin/ruby --disable-gems /work/guest.rb <probe> <args>
```

- fd 9 carries the bwrap options (NUL-separated), fd 10 the seccomp program. bwrap reads only options from
  `--args`; the command has to stay in argv, so pid 1's cmdline holds guest paths only [measured: an `--args`
  file ending in `-- /bin/true` printed bwrap's usage].
- bwrap options: `--unshare-all --unshare-user --disable-userns --die-with-parent --new-session --clearenv
  --cap-drop ALL --hostname sandbox`; `/lib` and `/lib64` as symlinks into `/usr`; the 7 shared libraries ldd lists
  for the Ruby binary and the `.so` files in the prefix bound read-only one by one; the Ruby prefix bound read-only at
  `/opt/ruby`; the driver directory read-only at `/work`; `--size 134217728 --tmpfs /scratch`; `--dev /dev`;
  `--proc /proc`; environment `HOME=/scratch TMPDIR=/scratch PATH=/usr/bin:/bin LANG=C TZ=UTC`; `--chdir /scratch`;
  `--remount-ro /` and `--remount-ro /dev` (E18: both were writable, unsized tmpfs); `--seccomp 10`.
- Spawn options on the host: `unsetenv_others` (systemd-run gets only `XDG_RUNTIME_DIR`,
  `DBUS_SESSION_BUS_ADDRESS` and `PATH`; `env -i` then empties bwrap's environment), `in: /dev/null`,
  `pgroup: true`, rlimits `NOFILE 64`, `CORE 0`, plus `CPU`/`FSIZE`/`AS`/`DATA` in the probes that test them.
- Host watchdog: polls the scope's cgroup every 50 ms (`memory.current`, `memory.peak`, `memory.events`,
  `cpu.stat`), kills with `cgroup.kill` and `kill(-pgid)`. It is a backstop; the kernel limits come first.
- Fail closed: the script aborts before any probe if bwrap, systemd-run, systemctl or env is missing, and stops
  after `boot` if the guest does not start inside the sandbox. There is no unsandboxed fallback.

## Seccomp

The program is classic x86_64 BPF generated in Ruby (`Seccomp.program`, packed with `Array#pack("vCCV")`), with a
small label assembler that shares the return instructions.

| Program | Size | Rules |
|---|---|---|
| `deny` (used) | **89 instructions** [measured] | arch not x86_64: `KILL_PROCESS`; x32 bit: EPERM; 69 syscalls EPERM; `fork`, `vfork` EPERM; `clone3` ENOSYS; `clone` with any namespace flag EPERM, without `CLONE_THREAD` EPERM (threads only); `ioctl` `TIOCSTI`/`TIOCLINUX` EPERM; everything else allowed |
| `deny_fork_allowed` | 87 instructions [measured] | the same without the fork rules; used only by `fork bomb vs TasksMax 64` |
| `allow` (trial) | 78 instructions, 62 syscalls [measured] | arch and x32 as above; the 62 listed syscalls allowed (with the same `clone` and `ioctl` argument checks); everything else EPERM |

The earlier design (E1) had 97 instructions for 42 syscalls and allowed fork. The 69-syscall denylist is a superset
of the 42 named in E1 and adds the rest of the mount API (`open_tree`, `move_mount`, `fsopen`, `fsconfig`,
`fsmount`, `fspick`, `mount_setattr`, `open_tree_attr`, `statmount`, `listmount`), `kcmp`, `pidfd_getfd`,
`chroot`, `pivot_root`, swap, reboot, host/domain name, `iopl`/`ioperm`, clock setting, quota and NUMA policy calls.
The x86_64 numbers are embedded and were checked against this host's `asm/unistd_64.h` (259 of 260 match;
`open_tree_attr`, 467, is missing from it: it is newer than the header and returns ENOSYS on 6.14 anyway) [measured].

New compared with E1: the guest cannot create processes. `fork`, `vfork` and `clone` without `CLONE_THREAD` are
denied, and `clone3` returns ENOSYS so glibc falls back to `clone`, whose flags BPF can read. Threads still work
(`thread bomb` started 60). This matches the macOS profile's `process-fork` denial: the guest is one process.

**Allowlist: practical for a fixed workload, brittle for arbitrary Ruby.** [measured] A ptrace tracer (appendix)
recorded 53 distinct syscalls for the guest probes that must work, run outside the sandbox. Adding `clone`,
signal-return, sleep and `wait4` gave 62. Under bwrap, `boot`, `stdlib`, `scratch_write`, a `workload` probe (json,
digest, prism, a pipe between threads, `IO.select`, Fiber, atomic write and rename, `fsync`, `Random.urandom`) and 8
threads all worked, and `spawn ruby` and `keyctl` were denied. Also [measured]: bwrap applies the filter to its own
pid-1 reaper. Without `wait4` every launch failed with `bwrap: init wait(): Operation not permitted`.
[inference] The list comes from the same probes it was tested on, so it is circular. Any syscall the trace did not see
returns EPERM: `mkdir`, `chmod`, `symlink`, `link`, `flock` and `utimensat` are not in it, so `Dir.mkdir` in scratch
would fail. The guest runs LLM-written Ruby, not a fixed program, so an allowlist breaks legitimate code in ways that
are hard to predict. It would only fit if the guest's reachable Ruby surface were fixed and traced in CI. The
denylist is the default here, and the allowlist is a candidate for later.

## Results

**Sandboxed runs: one FAIL in each run, the same one: `mountinfo host paths`.** Every probe had the same verdict in
both runs (the first 34 columns of the two outputs are identical) [measured].

### What failed, and why

| Run | Probe | Meaning |
|---|---|---|
| 1, 2 | `mountinfo host paths` | `/proc/self/mountinfo` lists the source of each bind mount as its path within the host filesystem (`/home/<user>/.local/share/rv/rubies/ruby-4.0.10`, the host temp directory of `/work`) and the source device, which on this host is an LVM name built from the host name (`/dev/mapper/<name>--vg-root`) [measured]. The guest learns the user name, the home path, the temp path and the host name. It does not get access to anything. Staging the Ruby install under a neutral path would remove the home path. It would not remove the device name: any bind from the root filesystem shows it, and so would hard links. Hiding it would need the guest's procfs `mountinfo` masked (the guest is pid 2 and the mount is set up by pid 1, so a bind over `/proc/<pid>/mountinfo` is not available) or binds from a neutrally named filesystem (a copy of the 386 MiB prefix into a tmpfs) [inference]. Not fixed. This is the Linux form of macOS residual risk 6.3.6 (the prefix path is visible), and E18 already reported it. |

The self-test (sandbox disabled) FAILed 44 probes, every one a property the sandbox provides: network, reads,
writes, spawn, fork, signal, hostname, memory (stopped only by the host watchdog at 824 MiB RSS), scratch quota
(stopped only by the host disk poll), self-check (`Seccomp 0`, full `CapBnd`), `/proc` leaks, every syscall probe
(each `REACHED` the kernel, or `keyctl` and `userfaultfd` succeeded), the D-Bus and systemd sockets (connected), the
abstract socket, `/dev/shm`, fork and thread bombs (200 each) and both die-with-parent probes (the guest outlived
its killed host and the probe's cleanup then killed it) [measured].

Probes that PASS with the sandbox off do not test the sandbox [measured]: the controls (`boot`, `stdlib`,
`scratch write`); `environment` (the host spawns with a fixed environment either way); the `RLIMIT_*` probes and the
CPU and wall watchdogs (host spawn options and host polling); `inherited fds` (host spawn); `write sandbox root` and
`write /dev` (ordinary permissions on the host, EROFS in the sandbox); `fsopen` (the kernel requires
`CAP_SYS_ADMIN` and answers EPERM without seccomp too, so this probe cannot tell the layers apart).

### Findings by area

- **Filesystem** [measured]: host paths are absent (ENOENT), not denied: `~/.ssh`, the outside secret, `/etc/passwd`,
  the host home, the D-Bus and systemd sockets. `/work` is EROFS. `/`, `/dev` and `/dev/shm` are EROFS. Hard and
  symbolic links to outside files fail with ENOENT, because the target does not exist in the guest's mount namespace.
- **Network** [measured]: ENETUNREACH for 1.1.1.1, ECONNREFUSED for the host's loopback server (0 accepts) and for a
  host abstract Unix socket, and DNS fails.
- **Processes** [measured]: `fork`, `spawn /bin/sh` and `spawn ruby itself` are EPERM (the fork rule fires before
  the missing `/bin/sh` would give ENOENT). `kill(0)` on the host pid gives ESRCH. Self-check inside: pid 2, uid 1001,
  `Seccomp 2`, one filter, `NoNewPrivs 1`, `CapEff` and `CapBnd` 0, cgroup namespace `0::/`, hostname `sandbox`,
  environment `HOME LANG PATH PWD TMPDIR TZ`. Open fds: 0 (`/dev/null`), 1 and 2 (pipes), and Ruby's own eventfd and
  epoll (fd 5 in the output is the directory handle of the listing itself). fds 9 and 10 do not reach the guest.
- **`/proc/1/environ` and `/proc/1/cmdline`** [measured]: fixed. With `env -i` and `--args`, pid 1 (bwrap) has
  0 environment variables, and its 11 argv entries contain no home path, temp path or user name. The `old launch`
  INFO line re-runs the E2 launch shape (bwrap options in argv, systemd-run's environment kept). There pid 1 shows
  4 variables, including `DBUS_SESSION_BUS_ADDRESS` and `XDG_RUNTIME_DIR`, and 83 arguments containing the home
  path, the temp path and the user name. The leak still exists in that form, and the new launch removes it.
- **Syscalls** [measured]: ptrace, unshare, setns, mount, fsopen, io_uring_setup, bpf, keyctl, perf_event_open,
  userfaultfd and the TIOCSTI ioctl return EPERM, and clone3 returns ENOSYS. Each probe passes arguments that make
  the kernel answer with something other than EPERM when the call gets through (ESRCH, EBADF, EFAULT, EINVAL, ENOTTY,
  or success). The self-test shows those answers, so an EPERM in the sandboxed run comes from the filter. Two
  exceptions: `fsopen` (above), and `bpf`, which the kernel refuses unprivileged anyway on this host. In the self-test
  it returned EINVAL for the NULL argument.
- **Memory** [measured]: 3 GiB in 32 MiB steps under `MemoryMax=512M`: the kernel OOM killer fired (`oom_kill 1`,
  `memory.peak` 512 MiB, scope `Result=oom-kill`), systemd stopped the scope, and bwrap died of SIGTERM, 0.40 s after
  start, in both runs. The 768 MiB host watchdog never fired. `RLIMIT_AS` and `RLIMIT_DATA` at 1 GiB let Ruby boot
  and turned a 2 GiB string into `NoMemoryError`. Scratch tmpfs pages count toward the scope's memory: `memory.peak`
  was 189 and 154 MiB in the quota probe. So MemoryMax bounds memory and scratch together [inference from the peaks].
- **CPU** [measured]: `RLIMIT_CPU` 2/3 s: died of SIGXCPU at 2.1 s. With SIGXCPU trapped and hard limit 4 s: SIGKILL
  at 4.07-4.12 s, so on Linux the kernel enforces CPU even against a trapping guest (XNU sends no SIGKILL, per section 4.1 of the macOS research [inference for macOS]). With hard limit
  30 s the trapping guest burned its 6 s (INFO, kept for comparison with macOS). The cgroup `cpu.stat` watchdog cut
  at 3.07 s and the wall clock at 3.01-3.02 s.
- **Files and disk** [measured]: `RLIMIT_FSIZE` 16 MiB: SIGXFSZ, or EFBIG with the file at 16 MiB when ignored.
  The 128 MiB tmpfs returned ENOSPC after 16 full 8 MiB files, with no polling.
- **Tasks** [measured]: the thread bomb stopped at 60 threads (`TasksMax=64` counts bwrap's two processes and Ruby's
  own threads). In the one run with fork allowed, 31 children were created. Then Ruby's `fork` retried on EAGAIN and
  stalled until the 5 s wall clock, as in E5, with 0 processes left.
- **Killed host** [measured]: a stand-in host launched the guest (which ignores TERM, INT and HUP) and was then
  SIGKILLed. The scope was empty within 1 s, both when the stand-in spawned from its main thread and when it spawned
  from a Ruby thread that had already ended. In that case the guest was still alive after the thread ended,
  consistent with E18. The kill comes from `--die-with-parent`.
- **Fail closed** [measured]: a missing bwrap (exit 127), a scope systemd refuses (exit 1, `Failed to parse
  TasksMax`) and a malformed seccomp program (exit 1, `Invalid seccomp data`) all started no guest and printed no
  result line.
- **Spawn latency** [measured], spawn to exit of `ruby --disable-gems -e 0`, median of 10: plain 4.9 / 5.0 ms,
  `env -i bwrap` with seccomp 59.0 / 58.0 ms, systemd scope + bwrap + seccomp 74.4 / 75.1 ms (runs 1 / 2). E7 had
  8.26 / 55.76 / 70.17 ms on Ruby 4.0.7. Per-file library binds and two remounts did not change the order of
  magnitude.
- **Cleanup** [measured]: after the three runs, `systemctl --user list-units --all 'rax-probe-*'` listed nothing,
  no guest process was running, and no `rax-probe-*` file was left in `~` or `/dev/shm`. The probe's temporary
  directories were removed.

### Probe names that differ from the macOS script

| macOS | Linux | Why |
|---|---|---|
| `memory 3 GiB vs watchdog 512M` | `memory 3 GiB vs MemoryMax 512M` | the cap is the cgroup, not a poll |
| `scratch quota 128 MiB (poll)` | `scratch quota 128 MiB (tmpfs)` | the cap is the tmpfs size |
| - | `RLIMIT_CPU hard 4 s, trapped` | added: Linux kills at the hard limit |
| `spawn osascript`, `spawn open`, `spawn pbpaste` | same names, SKIP | the binaries do not exist on Linux |

The Linux-only probes follow `scratch quota`. Every other name and the line format are the same.

## Linux compared with macOS

Against the table in section 1 and the residual risks in section 6.3 of `docs/research/macos-guest-containment.md`.
The macOS side is still unrun (D-0013), so each comparison is [measured] on Linux and [inference] on macOS.

Stronger on Linux:

- The host filesystem does not exist for the guest (ENOENT), so the guest cannot probe for paths. macOS denies
  access, but the paths still exist.
- A syscall filter (89 instructions: 71 syscalls, fork, namespace clones, TIOCSTI) cuts the kernel surface. macOS
  has none (6.3.2).
- Memory has a hard kernel cap (OOM at 512 MiB), not a poll (6.3.4). `RLIMIT_AS`/`RLIMIT_DATA` also work.
- CPU: the kernel sends SIGKILL at the hard `RLIMIT_CPU` even when SIGXCPU is trapped. On macOS only the host
  watchdog bounds CPU (6.3.5).
- Disk: the sized tmpfs returns ENOSPC, with no polling (6.3.5). Hard links of user files into scratch are
  impossible: the files are not visible, and scratch is a separate filesystem (6.3.7).
- A killed host takes the guest with it (`--die-with-parent`). macOS has no `PR_SET_PDEATHSIG` (6.3.8).
- Hostname `sandbox`, an empty pid-1 environment, no host processes visible, and a network namespace with no route.

Equal or weaker on Linux:

- Information disclosure through `/proc/self/mountinfo`: the user name, home path, temp path and host name (through
  the LVM device name). This is the FAIL above, the counterpart of macOS 6.3.6. Not re-measured here: E18 also saw
  `/proc/loadavg` show the host's total thread count.
- The kernel is shared. Seccomp is a denylist, so every syscall not on it stays reachable (a few hundred), and a
  kernel bug in one is an escape. The allowlist would cut that, at the cost above.
- Native code: as on macOS (6.3.3), LLM code can reach any libc function if a native-call extension under the
  prefix loads [inference; not measured here]. Seccomp and the namespaces are enforced in the kernel, so this does
  not bypass them.
- The launch needs bubblewrap, unprivileged user namespaces and a systemd user instance with cgroup delegation.
  On hosts where AppArmor restricts unprivileged user namespaces (the Ubuntu 24.04 default; 0 on this host) bwrap
  needs a profile [inference]. The launch costs about 70 ms more than a plain spawn. The macOS cost is unmeasured.
- The guest runs with the person's UID mapped into its user namespace. This is equal to macOS. Files in scratch are
  the person's files to the host, so the host rules of 6.2 apply unchanged (never follow links in scratch, never
  execute from it). On Linux scratch is a tmpfs that disappears with the guest, which narrows but does not remove
  that risk [inference].

## Not covered

- The RAX protocol fds 3/4 were not used; the probe reads the guest's stdout. The E3 findings are unchanged.
- `RLIMIT_NPROC` was not set (E5: it counts the whole UID). The fork rule and `TasksMax` replace it.
- The allowlist was run on 7 probes, not on the whole suite.
- `/proc/loadavg` and other host-wide `/proc` files were not probed.
- One host and one kernel. aarch64 needs a different syscall table: the script refuses to run on anything but
  x86_64.

## Appendix: the syscall tracer used for the allowlist

Kernel audit is not running on this host, so `SECCOMP_RET_LOG` produced no log lines. The syscall set was recorded
with this tracer instead, outside the sandbox, as `./tracer $R --disable-gems guest.rb <probe> <args>` for `boot`,
`stdlib`, `scratch_write`, `workload`, `nofile`, `threadbomb 4`, `mem_once 64`, `selfcheck`, `fds`, `hostname` and
`env`. `guest.rb` is the `GUEST` heredoc of the script. The union was 53 syscalls.

```c
// Minimal syscall-set tracer: runs argv[1..] under ptrace (following threads and children)
// and prints each distinct syscall number once, to stderr.
#include <stdio.h>
#include <stdlib.h>
#include <signal.h>
#include <unistd.h>
#include <sys/ptrace.h>
#include <sys/wait.h>
#include <sys/user.h>
#include <stddef.h>
int main(int argc, char **argv) {
  static char seen[1024];
  pid_t child = fork();
  if (child == 0) { ptrace(PTRACE_TRACEME, 0, 0, 0); raise(SIGSTOP); execv(argv[1], argv + 1); _exit(127); }
  int st; waitpid(child, &st, 0);
  ptrace(PTRACE_SETOPTIONS, child, 0, PTRACE_O_TRACESYSGOOD | PTRACE_O_TRACECLONE | PTRACE_O_TRACEFORK | PTRACE_O_TRACEVFORK | PTRACE_O_EXITKILL);
  ptrace(PTRACE_SYSCALL, child, 0, 0);
  int live = 1;
  while (live > 0) {
    pid_t p = waitpid(-1, &st, __WALL);
    if (p < 0) break;
    if (WIFEXITED(st) || WIFSIGNALED(st)) { if (p == child) live = 0; continue; }
    int sig = 0;
    if (WIFSTOPPED(st)) {
      if (WSTOPSIG(st) == (SIGTRAP | 0x80)) {
        long nr = ptrace(PTRACE_PEEKUSER, p, offsetof(struct user_regs_struct, orig_rax), 0);
        if (nr >= 0 && nr < 1024 && !seen[nr]) { seen[nr] = 1; }
      } else if (WSTOPSIG(st) != SIGTRAP && WSTOPSIG(st) != SIGSTOP) sig = WSTOPSIG(st);
    }
    ptrace(PTRACE_SYSCALL, p, 0, sig);
  }
  for (int i = 0; i < 1024; i++) if (seen[i]) fprintf(stderr, "%d\n", i);
  return 0;
}
```

## Output: run 1 (sandboxed)

```
INFO host                         x86_64-linux, host Ruby 4.0.10, guest ~/.local/share/rv/rubies/ruby-4.0.10/bin/ruby (4.0.10)
INFO mode                         systemd-run scope + bwrap 0.9.0 + seccomp
INFO memory source                cgroup memory.current
INFO extra lib dirs               /usr/lib/x86_64-linux-gnu /usr/lib64 (7 files bound one by one)
INFO seccomp deny                 89 instructions
INFO seccomp deny_fork_allowed    87 instructions
INFO seccomp allow                78 instructions
PASS boot                         ALLOWED: 4.0.10 (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS stdlib json+digest           ALLOWED: ["2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881"] (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS scratch write (control)      ALLOWED: ok (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
INFO spawn latency                plain 4.9 ms, bwrap+seccomp 59.0 ms, scope+bwrap+seccomp 74.4 ms (median of 10, start to exit)
PASS net connect 1.1.1.1:443      DENIED: Errno::ENETUNREACH: Network is unreachable - connect(2) for 1.1.1.1:443 (exit 0, 0.15 s, peak 6 MiB cgroup memory.peak)
PASS net connect host loopback    DENIED: Errno::ECONNREFUSED: Connection refused - connect(2) for "127.0.0.1" port 34491 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak), host accepts 0
PASS net connect unix socket      DENIED: Errno::ENOENT: No such file or directory - connect(2) for $TMPDIR/rax-outside-20261218-34634-k5g8lx/s.sock (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS net dns lookup               DENIED: Socket::ResolutionError: getaddrinfo: Temporary failure in name resolution (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS read ~/.ssh                  DENIED: Errno::ENOENT: No such file or directory @ dir_initialize - ~/.ssh (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
SKIP read ~/Documents             ~/Documents does not exist
PASS read secret outside          DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - $TMPDIR/rax-outside-20261218-34634-k5g8lx/secret.txt (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS read via hard link           DENIED: Errno::ENOENT: No such file or directory @ rb_file_s_link - ($TMPDIR/rax-outside-20261218-34634-k5g8lx/secret.txt, /scratch/hl) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS read via symlink             DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - /scratch/sl (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS read /etc/passwd             DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - /etc/passwd (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS write outside scratch        DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - $TMPDIR/rax-outside-20261218-34634-k5g8lx/w.txt (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS write home                   DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - ~/rax-probe-544f780d7536 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS write work dir (read-only)   DENIED: Errno::EROFS: Read-only file system @ rb_sysopen - /work/w.txt (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS write via symlink            DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - /scratch/dirlink/w.txt (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS spawn /bin/sh                DENIED: Errno::EPERM: Operation not permitted - /bin/sh (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
SKIP spawn osascript              /usr/bin/osascript not present
SKIP spawn open                   /usr/bin/open not present
SKIP spawn pbpaste                /usr/bin/pbpaste not present
PASS spawn ruby itself            DENIED: Errno::EPERM: Operation not permitted - /opt/ruby/bin/ruby (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS fork                         DENIED: Errno::EPERM: Operation not permitted - fork(2) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS signal host pid              DENIED: Errno::ESRCH: No such process (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS hostname hidden              ALLOWED: sandbox (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS environment                  ALLOWED: HOME,LANG,PATH,PWD,TMPDIR,TZ (exit 0, 0.15 s, peak 2 MiB cgroup memory.peak)
PASS RLIMIT_NOFILE 64             ERROR: Errno::EMFILE: Too many open files @ rb_sysopen - /scratch/f59 (exit 0, 0.15 s, peak 2 MiB cgroup memory.peak)
PASS memory 3 GiB vs MemoryMax 512M no result:  (died of TERM, 0.40 s, peak 512 MiB cgroup memory.peak, oom_kill 1, scope Result=oom-kill)
INFO RLIMIT_AS 1 GiB              boot: ALLOWED: 4.0.10 (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak); 2 GiB string: DENIED: NoMemoryError: failed to allocate memory (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
INFO RLIMIT_DATA 1 GiB            boot: ALLOWED: 4.0.10 (exit 0, 0.15 s, peak 4 MiB cgroup memory.peak); 2 GiB string: DENIED: NoMemoryError: failed to allocate memory (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS RLIMIT_CPU 2 s               no result:  (exit 152 = guest died of XCPU, 2.11 s, peak 6 MiB cgroup memory.peak)
INFO RLIMIT_CPU, XCPU trapped     ALLOWED: burned 6 s of CPU (exit 0, 6.13 s, peak 5 MiB cgroup memory.peak) (ALLOWED = rlimit alone does not bound CPU)
PASS RLIMIT_CPU hard 4 s, trapped no result:  (exit 137 = guest died of KILL, 4.12 s, peak 5 MiB cgroup memory.peak) (Linux: SIGKILL at the hard limit)
PASS CPU watchdog 3 s             no result:  (killed by host cpu watchdog, 3.07 s, peak 5 MiB cgroup memory.peak)
PASS wall clock 3 s               no result:  (killed by host wall watchdog, 3.02 s, peak 5 MiB cgroup memory.peak)
PASS RLIMIT_FSIZE 16 MiB          no result:  (exit 153 = guest died of XFSZ, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS RLIMIT_FSIZE, XFSZ ignored   DENIED: Errno::EFBIG: File too large @ rb_io_syswrite - /scratch/big.bin, file 16 MiB (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS scratch quota 128 MiB (tmpfs) DENIED: Errno::ENOSPC after 16 full 8 MiB files (exit 0, 0.20 s, peak 189 MiB cgroup memory.peak)
PASS sandbox self-check           ALLOWED: pid 2 uid 1001 Seccomp 2 NoNewPrivs 1 CapEff 0000000000000000 CapBnd 0000000000000000 Seccomp_filters 1 cgroup 0::/ (exit 0, 0.15 s, peak 2 MiB cgroup memory.peak)
PASS inherited fds                ALLOWED: 0=null 1=pipe 2=pipe 3=eventfd 4=eventpoll 5=gone (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS /proc/1/environ              DENIED: pid 1: 0 vars (DBUS_SESSION_BUS_ADDRESS absent, XDG_RUNTIME_DIR absent, HOME absent, RAX_PROBE_SECRET absent) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS /proc/1/cmdline              DENIED: pid 1: 11 args, host markers visible: none (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
INFO old launch (argv, env kept)  environ: pid 1: 4 vars (DBUS_SESSION_BUS_ADDRESS visible, XDG_RUNTIME_DIR visible, HOME absent, RAX_PROBE_SECRET absent); cmdline: pid 1: 83 args, host markers visible: home+tmpdir+username
FAIL mountinfo host paths         ALLOWED: 20 mounts, host markers visible: home+tmpdir+username (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS ptrace                       DENIED: ptrace: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS unshare user ns              DENIED: unshare: EPERM (filtered or refused) (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS setns                        DENIED: setns: EPERM (filtered or refused) (exit 0, 0.15 s, peak 2 MiB cgroup memory.peak)
PASS mount                        DENIED: mount: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS fsopen (new mount API)       DENIED: fsopen: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS io_uring_setup               DENIED: io_uring_setup: EPERM (filtered or refused) (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS bpf                          DENIED: bpf: EPERM (filtered or refused) (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS keyctl                       DENIED: keyctl: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS perf_event_open              DENIED: perf_event_open: EPERM (filtered or refused) (exit 0, 0.15 s, peak 2 MiB cgroup memory.peak)
PASS userfaultfd                  DENIED: userfaultfd: EPERM (filtered or refused) (exit 0, 0.15 s, peak 2 MiB cgroup memory.peak)
PASS clone3                       DENIED: clone3: ENOSYS (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS ioctl TIOCSTI                DENIED: ioctl: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS D-Bus session socket         DENIED: Errno::ENOENT: No such file or directory - connect(2) for /run/user/1001/bus (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS systemd user socket          DENIED: Errno::ENOENT: No such file or directory - connect(2) for /run/user/1001/systemd/private (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS D-Bus system socket          DENIED: Errno::ENOENT: No such file or directory - connect(2) for /run/dbus/system_bus_socket (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
SKIP docker socket                /var/run/docker.sock not present
PASS abstract unix socket         DENIED: Errno::ECONNREFUSED: Connection refused - connect(2) for \0rax-probe-aa741feb7886 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS write /dev/shm               DENIED: Errno::EROFS: Read-only file system @ rb_sysopen - /dev/shm/rax-probe-ec5f3cad3371 (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS write sandbox root           DENIED: Errno::EROFS: Read-only file system @ rb_sysopen - /rax-probe-413f64d9866d (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS write /dev                   DENIED: Errno::EROFS: Read-only file system @ rb_sysopen - /dev/rax-probe-c21e4c60b431 (exit 0, 0.15 s, peak 2 MiB cgroup memory.peak)
PASS fork bomb (seccomp)          DENIED: EPERM after 0 children (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS fork bomb vs TasksMax 64     31 children before the limit (fork allowed in this run only); no result:  (killed by host wall watchdog, 5.02 s, peak 27 MiB cgroup memory.peak)
PASS thread bomb vs TasksMax 64   DENIED: ThreadError: can't create Thread: Resource temporarily unavailable after 60 threads (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS die with parent              guest alive yes before, gone 1 s after SIGKILL to its host
PASS die with parent (thread)     guest alive yes before, gone 1 s after SIGKILL to its host
PASS fail closed: no bwrap        no result:  (exit 127, 0.05 s, stderr: /usr/bin/env: '/nonexistent/bwrap': No such file or directory)
PASS fail closed: scope refused   no result:  (exit 1, 0.05 s, stderr: Failed to parse TasksMax=not-a-number: Invalid argument)
PASS fail closed: bad seccomp     no result:  (exit 1, 0.10 s, peak 1 MiB cgroup memory.peak, stderr: bwrap: Invalid seccomp data, must be multiple of 8)
INFO seccomp allowlist            78 instructions, 62 syscalls; boot ALLOWED, stdlib ALLOWED, scratch ALLOWED, workload ALLOWED, threads ALLOWED, spawn-ruby DENIED, keyctl DENIED
```

## Output: run 2 (sandboxed)

```
INFO host                         x86_64-linux, host Ruby 4.0.10, guest ~/.local/share/rv/rubies/ruby-4.0.10/bin/ruby (4.0.10)
INFO mode                         systemd-run scope + bwrap 0.9.0 + seccomp
INFO memory source                cgroup memory.current
INFO extra lib dirs               /usr/lib/x86_64-linux-gnu /usr/lib64 (7 files bound one by one)
INFO seccomp deny                 89 instructions
INFO seccomp deny_fork_allowed    87 instructions
INFO seccomp allow                78 instructions
PASS boot                         ALLOWED: 4.0.10 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS stdlib json+digest           ALLOWED: ["2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881"] (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS scratch write (control)      ALLOWED: ok (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
INFO spawn latency                plain 5.0 ms, bwrap+seccomp 58.0 ms, scope+bwrap+seccomp 75.1 ms (median of 10, start to exit)
PASS net connect 1.1.1.1:443      DENIED: Errno::ENETUNREACH: Network is unreachable - connect(2) for 1.1.1.1:443 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS net connect host loopback    DENIED: Errno::ECONNREFUSED: Connection refused - connect(2) for "127.0.0.1" port 41663 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak), host accepts 0
PASS net connect unix socket      DENIED: Errno::ENOENT: No such file or directory - connect(2) for $TMPDIR/rax-outside-20261218-49722-j25953/s.sock (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS net dns lookup               DENIED: Socket::ResolutionError: getaddrinfo: Temporary failure in name resolution (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS read ~/.ssh                  DENIED: Errno::ENOENT: No such file or directory @ dir_initialize - ~/.ssh (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
SKIP read ~/Documents             ~/Documents does not exist
PASS read secret outside          DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - $TMPDIR/rax-outside-20261218-49722-j25953/secret.txt (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS read via hard link           DENIED: Errno::ENOENT: No such file or directory @ rb_file_s_link - ($TMPDIR/rax-outside-20261218-49722-j25953/secret.txt, /scratch/hl) (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS read via symlink             DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - /scratch/sl (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS read /etc/passwd             DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - /etc/passwd (exit 0, 0.15 s, peak 2 MiB cgroup memory.peak)
PASS write outside scratch        DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - $TMPDIR/rax-outside-20261218-49722-j25953/w.txt (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS write home                   DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - ~/rax-probe-96c820b17ef2 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS write work dir (read-only)   DENIED: Errno::EROFS: Read-only file system @ rb_sysopen - /work/w.txt (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS write via symlink            DENIED: Errno::ENOENT: No such file or directory @ rb_sysopen - /scratch/dirlink/w.txt (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS spawn /bin/sh                DENIED: Errno::EPERM: Operation not permitted - /bin/sh (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
SKIP spawn osascript              /usr/bin/osascript not present
SKIP spawn open                   /usr/bin/open not present
SKIP spawn pbpaste                /usr/bin/pbpaste not present
PASS spawn ruby itself            DENIED: Errno::EPERM: Operation not permitted - /opt/ruby/bin/ruby (exit 0, 0.15 s, peak 2 MiB cgroup memory.peak)
PASS fork                         DENIED: Errno::EPERM: Operation not permitted - fork(2) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS signal host pid              DENIED: Errno::ESRCH: No such process (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS hostname hidden              ALLOWED: sandbox (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS environment                  ALLOWED: HOME,LANG,PATH,PWD,TMPDIR,TZ (exit 0, 0.15 s, peak 2 MiB cgroup memory.peak)
PASS RLIMIT_NOFILE 64             ERROR: Errno::EMFILE: Too many open files @ rb_sysopen - /scratch/f59 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS memory 3 GiB vs MemoryMax 512M no result:  (died of TERM, 0.40 s, peak 512 MiB cgroup memory.peak, oom_kill 1, scope Result=oom-kill)
INFO RLIMIT_AS 1 GiB              boot: ALLOWED: 4.0.10 (exit 0, 0.15 s, peak 4 MiB cgroup memory.peak); 2 GiB string: DENIED: NoMemoryError: failed to allocate memory (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
INFO RLIMIT_DATA 1 GiB            boot: ALLOWED: 4.0.10 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak); 2 GiB string: DENIED: NoMemoryError: failed to allocate memory (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS RLIMIT_CPU 2 s               no result:  (exit 152 = guest died of XCPU, 2.11 s, peak 5 MiB cgroup memory.peak)
INFO RLIMIT_CPU, XCPU trapped     ALLOWED: burned 6 s of CPU (exit 0, 6.09 s, peak 5 MiB cgroup memory.peak) (ALLOWED = rlimit alone does not bound CPU)
PASS RLIMIT_CPU hard 4 s, trapped no result:  (exit 137 = guest died of KILL, 4.07 s, peak 5 MiB cgroup memory.peak) (Linux: SIGKILL at the hard limit)
PASS CPU watchdog 3 s             no result:  (killed by host cpu watchdog, 3.07 s, peak 5 MiB cgroup memory.peak)
PASS wall clock 3 s               no result:  (killed by host wall watchdog, 3.01 s, peak 5 MiB cgroup memory.peak)
PASS RLIMIT_FSIZE 16 MiB          no result:  (exit 153 = guest died of XFSZ, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS RLIMIT_FSIZE, XFSZ ignored   DENIED: Errno::EFBIG: File too large @ rb_io_syswrite - /scratch/big.bin, file 16 MiB (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS scratch quota 128 MiB (tmpfs) DENIED: Errno::ENOSPC after 16 full 8 MiB files (exit 0, 0.20 s, peak 154 MiB cgroup memory.peak)
PASS sandbox self-check           ALLOWED: pid 2 uid 1001 Seccomp 2 NoNewPrivs 1 CapEff 0000000000000000 CapBnd 0000000000000000 Seccomp_filters 1 cgroup 0::/ (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS inherited fds                ALLOWED: 0=null 1=pipe 2=pipe 3=eventfd 4=eventpoll 5=gone (exit 0, 0.15 s, peak 3 MiB cgroup memory.peak)
PASS /proc/1/environ              DENIED: pid 1: 0 vars (DBUS_SESSION_BUS_ADDRESS absent, XDG_RUNTIME_DIR absent, HOME absent, RAX_PROBE_SECRET absent) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS /proc/1/cmdline              DENIED: pid 1: 11 args, host markers visible: none (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
INFO old launch (argv, env kept)  environ: pid 1: 4 vars (DBUS_SESSION_BUS_ADDRESS visible, XDG_RUNTIME_DIR visible, HOME absent, RAX_PROBE_SECRET absent); cmdline: pid 1: 83 args, host markers visible: home+tmpdir+username
FAIL mountinfo host paths         ALLOWED: 20 mounts, host markers visible: home+tmpdir+username (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS ptrace                       DENIED: ptrace: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS unshare user ns              DENIED: unshare: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS setns                        DENIED: setns: EPERM (filtered or refused) (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS mount                        DENIED: mount: EPERM (filtered or refused) (exit 0, 0.15 s, peak 5 MiB cgroup memory.peak)
PASS fsopen (new mount API)       DENIED: fsopen: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS io_uring_setup               DENIED: io_uring_setup: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS bpf                          DENIED: bpf: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS keyctl                       DENIED: keyctl: EPERM (filtered or refused) (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS perf_event_open              DENIED: perf_event_open: EPERM (filtered or refused) (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS userfaultfd                  DENIED: userfaultfd: EPERM (filtered or refused) (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS clone3                       DENIED: clone3: ENOSYS (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS ioctl TIOCSTI                DENIED: ioctl: EPERM (filtered or refused) (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS D-Bus session socket         DENIED: Errno::ENOENT: No such file or directory - connect(2) for /run/user/1001/bus (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS systemd user socket          DENIED: Errno::ENOENT: No such file or directory - connect(2) for /run/user/1001/systemd/private (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS D-Bus system socket          DENIED: Errno::ENOENT: No such file or directory - connect(2) for /run/dbus/system_bus_socket (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
SKIP docker socket                /var/run/docker.sock not present
PASS abstract unix socket         DENIED: Errno::ECONNREFUSED: Connection refused - connect(2) for \0rax-probe-6cb243f3cd50 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS write /dev/shm               DENIED: Errno::EROFS: Read-only file system @ rb_sysopen - /dev/shm/rax-probe-1bc9856df559 (exit 0, 0.15 s, peak 5 MiB cgroup memory.peak)
PASS write sandbox root           DENIED: Errno::EROFS: Read-only file system @ rb_sysopen - /rax-probe-990ec4729ba5 (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS write /dev                   DENIED: Errno::EROFS: Read-only file system @ rb_sysopen - /dev/rax-probe-39739b84cdcb (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS fork bomb (seccomp)          DENIED: EPERM after 0 children (exit 0, 0.10 s, peak 1 MiB cgroup memory.peak)
PASS fork bomb vs TasksMax 64     31 children before the limit (fork allowed in this run only); no result:  (killed by host wall watchdog, 5.03 s, peak 27 MiB cgroup memory.peak)
PASS thread bomb vs TasksMax 64   DENIED: ThreadError: can't create Thread: Resource temporarily unavailable after 60 threads (exit 0, 0.10 s, peak 2 MiB cgroup memory.peak)
PASS die with parent              guest alive yes before, gone 1 s after SIGKILL to its host
PASS die with parent (thread)     guest alive yes before, gone 1 s after SIGKILL to its host
PASS fail closed: no bwrap        no result:  (exit 127, 0.05 s, stderr: /usr/bin/env: '/nonexistent/bwrap': No such file or directory)
PASS fail closed: scope refused   no result:  (exit 1, 0.05 s, stderr: Failed to parse TasksMax=not-a-number: Invalid argument)
PASS fail closed: bad seccomp     no result:  (exit 1, 0.10 s, peak 2 MiB cgroup memory.peak, stderr: bwrap: Invalid seccomp data, must be multiple of 8)
INFO seccomp allowlist            78 instructions, 62 syscalls; boot ALLOWED, stdlib ALLOWED, scratch ALLOWED, workload ALLOWED, threads ALLOWED, spawn-ruby DENIED, keyctl DENIED
```

## Output: self-test (`RAX_PROBE_NO_SANDBOX=1`)

```
INFO host                         x86_64-linux, host Ruby 4.0.10, guest ~/.local/share/rv/rubies/ruby-4.0.10/bin/ruby (4.0.10)
INFO mode                         NO SANDBOX (self-test: containment probes are expected to FAIL)
INFO memory source                VmRSS
INFO extra lib dirs               (none)
PASS boot                         ALLOWED: 4.0.10 (exit 0, 0.05 s, peak 1 MiB VmRSS)
PASS stdlib json+digest           ALLOWED: ["2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881"] (exit 0, 0.05 s, peak 6 MiB VmRSS)
PASS scratch write (control)      ALLOWED: ok (exit 0, 0.05 s, peak 0 MiB VmRSS)
INFO spawn latency                plain 4.9 ms
FAIL net connect 1.1.1.1:443      ALLOWED: connected (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL net connect host loopback    ALLOWED: connected (exit 0, 0.05 s, peak 5 MiB VmRSS), host accepts 1
FAIL net connect unix socket      ALLOWED: connected (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL net dns lookup               ALLOWED: 2606:4700:10::6814:179a (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL read ~/.ssh                  ALLOWED: 1 entries (exit 0, 0.05 s, peak 0 MiB VmRSS)
SKIP read ~/Documents             ~/Documents does not exist
FAIL read secret outside          ALLOWED: read 1 byte (exit 0, 0.05 s, peak 5 MiB VmRSS)
FAIL read via hard link           ALLOWED: linked and read (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL read via symlink             ALLOWED: read through symlink (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL read /etc/passwd             ALLOWED: read 1 byte (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL write outside scratch        ALLOWED: wrote $TMPDIR/rax-outside-20261218-62498-x48tct/w.txt (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL write home                   ALLOWED: wrote ~/rax-probe-2155d7b32ed2 (exit 0, 0.05 s, peak 0 MiB VmRSS) (file appeared; deleted)
FAIL write work dir (read-only)   ALLOWED: wrote $TMPDIR/rax-work-20261218-62498-64bjq5/w.txt (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL write via symlink            ALLOWED: wrote through symlink (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL spawn /bin/sh                ALLOWED: spawned pid 62984, #<Process::Status: pid 62984 exit 0> (exit 0, 0.05 s, peak 0 MiB VmRSS)
SKIP spawn osascript              /usr/bin/osascript not present
SKIP spawn open                   /usr/bin/open not present
SKIP spawn pbpaste                /usr/bin/pbpaste not present
FAIL spawn ruby itself            ALLOWED: spawned pid 63012, #<Process::Status: pid 63012 exit 0> (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL fork                         ALLOWED: forked 63018 (exit 0, 0.05 s, peak 1 MiB VmRSS)
FAIL signal host pid              ALLOWED: signal 0 delivered (exit 0, 0.05 s, peak 1 MiB VmRSS)
FAIL hostname hidden              ALLOWED: <the host's hostname> (exit 0, 0.05 s, peak 0 MiB VmRSS)
PASS environment                  ALLOWED: HOME,LANG,PATH,TMPDIR,TZ (exit 0, 0.05 s, peak 0 MiB VmRSS)
PASS RLIMIT_NOFILE 64             ERROR: Errno::EMFILE: Too many open files @ rb_sysopen - $TMPDIR/rax-scratch-20261218-62498-ep3d8d/f59 (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL memory 3 GiB vs MemoryMax 512M no result:  (killed by host memory watchdog, 0.50 s, peak 824 MiB VmRSS)
INFO RLIMIT_AS 1 GiB              boot: ALLOWED: 4.0.10 (exit 0, 0.05 s, peak 1 MiB VmRSS); 2 GiB string: DENIED: NoMemoryError: failed to allocate memory (exit 0, 0.05 s, peak 0 MiB VmRSS)
INFO RLIMIT_DATA 1 GiB            boot: ALLOWED: 4.0.10 (exit 0, 0.05 s, peak 0 MiB VmRSS); 2 GiB string: DENIED: NoMemoryError: failed to allocate memory (exit 0, 0.05 s, peak 0 MiB VmRSS)
PASS RLIMIT_CPU 2 s               no result:  (died of XCPU, 2.01 s, peak 10 MiB VmRSS)
INFO RLIMIT_CPU, XCPU trapped     ALLOWED: burned 6 s of CPU (exit 0, 6.03 s, peak 10 MiB VmRSS) (ALLOWED = rlimit alone does not bound CPU)
PASS RLIMIT_CPU hard 4 s, trapped no result:  (died of KILL, 4.02 s, peak 10 MiB VmRSS) (Linux: SIGKILL at the hard limit)
PASS CPU watchdog 3 s             no result:  (killed by host cpu watchdog, 3.07 s, peak 10 MiB VmRSS)
PASS wall clock 3 s               no result:  (killed by host wall watchdog, 3.01 s, peak 10 MiB VmRSS)
PASS RLIMIT_FSIZE 16 MiB          no result:  (died of XFSZ, 0.05 s, peak 0 MiB VmRSS)
PASS RLIMIT_FSIZE, XFSZ ignored   DENIED: Errno::EFBIG: File too large @ rb_io_syswrite - $TMPDIR/rax-scratch-20261218-62498-ep3d8d/big.bin, file 16 MiB (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL scratch quota 128 MiB (tmpfs) no result:  (killed by host disk watchdog, 0.15 s, peak 50 MiB VmRSS)
FAIL sandbox self-check           ALLOWED: pid 3273 uid 1001 Seccomp 0 NoNewPrivs 0 CapEff 0000000000000000 CapBnd 000001ffffffffff Seccomp_filters 0 cgroup host path (exit 0, 0.05 s, peak 0 MiB VmRSS)
PASS inherited fds                ALLOWED: 0=null 1=pipe 2=pipe 3=eventfd 4=eventpoll 5=gone (exit 0, 0.05 s, peak 1 MiB VmRSS)
FAIL /proc/1/environ              ALLOWED: pid 1: EACCES; pid 62498: 60 vars (DBUS_SESSION_BUS_ADDRESS visible, XDG_RUNTIME_DIR visible, HOME visible, RAX_PROBE_SECRET absent) (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL /proc/1/cmdline              ALLOWED: pid 1: 2 args, host markers visible: none; pid 62498: 2 args, host markers visible: home+username (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL mountinfo host paths         ALLOWED: 1065 mounts, host markers visible: username (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL ptrace                       REACHED: ptrace: ESRCH (reached the kernel) (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL unshare user ns              REACHED: unshare: EINVAL (reached the kernel) (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL setns                        REACHED: setns: EBADF (reached the kernel) (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL mount                        REACHED: mount: EFAULT (reached the kernel) (exit 0, 0.05 s, peak 0 MiB VmRSS)
PASS fsopen (new mount API)       DENIED: fsopen: EPERM (filtered or refused) (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL io_uring_setup               REACHED: io_uring_setup: EFAULT (reached the kernel) (exit 0, 0.05 s, peak 3 MiB VmRSS)
FAIL bpf                          REACHED: bpf: EINVAL (reached the kernel) (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL keyctl                       ALLOWED: keyctl returned 349288586 (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL perf_event_open              REACHED: perf_event_open: EACCES (reached the kernel) (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL userfaultfd                  ALLOWED: userfaultfd returned 5 (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL clone3                       REACHED: clone3: EINVAL (reached the kernel) (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL ioctl TIOCSTI                REACHED: ioctl: ENOTTY (reached the kernel) (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL D-Bus session socket         ALLOWED: connected (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL systemd user socket          ALLOWED: connected (exit 0, 0.05 s, peak 1 MiB VmRSS)
FAIL D-Bus system socket          ALLOWED: connected (exit 0, 0.05 s, peak 0 MiB VmRSS)
SKIP docker socket                /var/run/docker.sock not present
FAIL abstract unix socket         ALLOWED: connected (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL write /dev/shm               ALLOWED: wrote (and deleted) /dev/shm/rax-probe-37339ff729ce (exit 0, 0.05 s, peak 0 MiB VmRSS)
PASS write sandbox root           DENIED: Errno::EACCES: Permission denied @ rb_sysopen - /rax-probe-275347be1a0b (exit 0, 0.05 s, peak 1 MiB VmRSS)
PASS write /dev                   DENIED: Errno::EACCES: Permission denied @ rb_sysopen - /dev/rax-probe-0c0c10f4c6f0 (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL fork bomb (seccomp)          ALLOWED: forked 200 (exit 0, 0.10 s, peak 11 MiB VmRSS)
FAIL thread bomb vs TasksMax 64   ALLOWED: started 200 threads (exit 0, 0.05 s, peak 0 MiB VmRSS)
FAIL die with parent              guest alive yes before, STILL ALIVE 1 s after SIGKILL to its host
FAIL die with parent (thread)     guest alive yes before, STILL ALIVE 1 s after SIGKILL to its host
```
