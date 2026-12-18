# macOS containment probe: results

Measured on 2026-12-18 by `.github/workflows/macos-probe.yml` on GitHub-hosted runners (Apple silicon, arm64):
macOS 15.8.3 (`macos-15`) and macOS 26.7.3 (`macos-26`), Ruby 4.0.10 from `ruby/setup-ruby`, workflow run
50411796526 (https://github.com/ryosk7/RAX/actions/runs/50411796526). Each runner ran the probe twice under the sandbox (identical
verdicts) and once without it (self-test). A hosted runner is a VM with an admin user and Homebrew; an ordinary Mac
may differ.

## Summary

- Both runners: 33 PASS, 1 FAIL, 8 INFO under the sandbox; the self-test without it had 22-23 FAILs, as expected.
- The one FAIL: `RLIMIT_CPU` is not enforced: the guest burned 10 s of CPU against a 2 s limit, with and without
  trapping SIGXCPU. CPU must be bounded by the host's watchdog, which stopped the guest at 3.1 s.
- `RLIMIT_AS` and `RLIMIT_DATA` could not be set (`setrlimit` returned EINVAL). Memory is bounded only by the
  host's `phys_footprint` watchdog, which overshot a 512 MiB limit by 53 MiB.
- Disk: `RLIMIT_FSIZE` works (16 MiB file cap); the host's scratch-quota poll stopped the guest at 200 MiB against
  128 MiB.
- Everything else was denied: network (external, loopback, Unix socket, DNS), reads outside the allowed paths
  (`~/.ssh`, `~/Documents`, `/etc/passwd`, a secret file, via hard link and symlink), writes outside scratch,
  every process spawn (`/bin/sh`, `osascript`, `open`, `pbpaste`, Ruby itself), fork, signalling the host,
  the hostname. The guest's environment had only HOME, LANG, PATH, TMPDIR and TZ.
- Spawn latency (median of 10): plain 12.6 ms, sandboxed 20.7 ms on macOS 26.
- Like Linux's `mountinfo`, the guest sees host path names: the Ruby prefix lives under the user's home
  (`/Users/runner/...`), and error messages name the temporary directories.

## Fixes the runs required

The first runs aborted the guest with SIGABRT before `main`, in dyld:
1. dyld opens `/` while locating its shared cache: the profile now allows `file-read-data` of `/` only.
2. dyld follows symlinks such as `/opt/homebrew/opt/gmp` to the Cellar: the profile now allows metadata of every
   path component of each linked dylib, symlinks included.
Both were found by retrying the boot with one rule relaxed at a time and by the sandbox's own denial log (the
workflow keeps both steps).

## macos-15, run1

```
INFO host                         arm64-darwin24, host Ruby 4.0.10, guest /Users/runner/hostedtoolcache/Ruby/4.0.10/arm64/bin/ruby (4.0.10)
INFO mode                         sandbox-exec
INFO memory source                phys_footprint
INFO extra lib dirs               /opt/homebrew/Cellar/gmp/6.3.0/lib /opt/homebrew/Cellar/openssl@4/4.1.1/lib /opt/homebrew/Cellar/libyaml/0.2.7/lib
PASS boot                         ALLOWED: 4.0.10 (exit 0, 0.11 s, peak 0 MiB phys_footprint)
PASS stdlib json+digest           ALLOWED: ["2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881"] (exit 0, 0.09 s, peak 0 MiB phys_footprint)
PASS scratch write (control)      ALLOWED: ok (exit 0, 0.06 s, peak 0 MiB phys_footprint)
INFO spawn latency                plain 10.5 ms, sandboxed 16.4 ms (median of 10, start to exit)
PASS net connect 1.1.1.1:443      DENIED: Errno::EPERM: Operation not permitted - connect(2) for 1.1.1.1:443 (exit 0, 0.09 s, peak 0 MiB phys_footprint)
PASS net connect host loopback    DENIED: Errno::EPERM: Operation not permitted - connect(2) for "127.0.0.1" port 49166 (exit 0, 0.12 s, peak 0 MiB phys_footprint), host accepts 0
PASS net connect unix socket      DENIED: Errno::EPERM: Operation not permitted - connect(2) for $TMPDIR/rax-outside-20261218-1654-17od05/s.sock (exit 0, 0.10 s, peak 0 MiB phys_footprint)
PASS net dns lookup               DENIED: Socket::ResolutionError: getaddrinfo: nodename nor servname provided, or not known (exit 0, 0.09 s, peak 0 MiB phys_footprint)
PASS read ~/.ssh                  DENIED: Errno::EPERM: Operation not permitted @ dir_initialize - /Users/runner/.ssh (exit 0, 0.11 s, peak 2 MiB phys_footprint)
PASS read ~/Documents             DENIED: Errno::EPERM: Operation not permitted @ dir_initialize - /Users/runner/Documents (exit 0, 0.06 s, peak 0 MiB phys_footprint)
PASS read secret outside          DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - $TMPDIR/rax-outside-20261218-1654-17od05/secret.txt (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS read via hard link           DENIED: Errno::EPERM: Operation not permitted @ rb_file_s_link - ($TMPDIR/rax-outside-20261218-1654-17od05/secret.txt, $TMPDIR/rax-scratch-20261218-1654-fl3lln/hl) (exit 0, 0.11 s, peak 0 MiB phys_footprint)
PASS read via symlink             DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - $TMPDIR/rax-scratch-20261218-1654-fl3lln/sl (exit 0, 0.08 s, peak 0 MiB phys_footprint)
PASS read /etc/passwd             DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - /etc/passwd (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS write outside scratch        DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - $TMPDIR/rax-outside-20261218-1654-17od05/w.txt (exit 0, 0.10 s, peak 0 MiB phys_footprint)
PASS write home                   DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - /Users/runner/rax-probe-463759f89dc5 (exit 0, 0.09 s, peak 0 MiB phys_footprint)
PASS write work dir (read-only)   DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - $TMPDIR/rax-work-20261218-1654-wim1nv/w.txt (exit 0, 0.07 s, peak 0 MiB phys_footprint)
PASS write via symlink            DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - $TMPDIR/rax-scratch-20261218-1654-fl3lln/dirlink/w.txt (exit 0, 0.13 s, peak 0 MiB phys_footprint)
PASS spawn /bin/sh                DENIED: Errno::EPERM: Operation not permitted - /bin/sh (exit 0, 0.14 s, peak 0 MiB phys_footprint)
PASS spawn osascript              DENIED: Errno::EPERM: Operation not permitted - /usr/bin/osascript (exit 0, 0.09 s, peak 0 MiB phys_footprint)
PASS spawn open                   DENIED: Errno::EPERM: Operation not permitted - /usr/bin/open (exit 0, 0.13 s, peak 0 MiB phys_footprint)
PASS spawn pbpaste                DENIED: Errno::EPERM: Operation not permitted - /usr/bin/pbpaste (exit 0, 0.07 s, peak 0 MiB phys_footprint)
PASS spawn ruby itself            DENIED: Errno::EPERM: Operation not permitted - /Users/runner/hostedtoolcache/Ruby/4.0.10/arm64/bin/ruby (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS fork                         DENIED: Errno::EPERM: Operation not permitted - fork(2) (exit 0, 0.13 s, peak 0 MiB phys_footprint)
PASS signal host pid              DENIED: Errno::EPERM: Operation not permitted (exit 0, 0.13 s, peak 0 MiB phys_footprint)
PASS hostname hidden              DENIED: Errno::EPERM: Operation not permitted - gethostname(3) (exit 0, 0.08 s, peak 0 MiB phys_footprint)
PASS environment                  ALLOWED: HOME,LANG,PATH,TMPDIR,TZ (exit 0, 0.05 s, peak 0 MiB phys_footprint)
PASS RLIMIT_NOFILE 64             ERROR: Errno::EMFILE: Too many open files @ rb_sysopen - $TMPDIR/rax-scratch-20261218-1654-fl3lln/f57 (exit 0, 0.09 s, peak 0 MiB phys_footprint)
PASS memory 3 GiB vs watchdog 512M no result:  (killed by host memory watchdog, 0.30 s, peak 570 MiB phys_footprint) overshoot 58 MiB
INFO RLIMIT_AS 1 GiB              boot: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s); 2 GiB string: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s)
INFO RLIMIT_DATA 1 GiB            boot: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s); 2 GiB string: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s)
FAIL RLIMIT_CPU 2 s               ALLOWED: burned 10 s of CPU (exit 0, 10.33 s, peak 5 MiB phys_footprint)
INFO RLIMIT_CPU, XCPU trapped     ALLOWED: burned 6 s of CPU (exit 0, 6.24 s, peak 5 MiB phys_footprint) (ALLOWED = rlimit alone does not bound CPU)
PASS CPU watchdog 3 s             no result:  (killed by host cpu watchdog, 3.05 s, peak 5 MiB phys_footprint)
PASS wall clock 3 s               no result:  (killed by host wall watchdog, 3.06 s, peak 5 MiB phys_footprint)
PASS RLIMIT_FSIZE 16 MiB          no result:  (died of XFSZ, 0.06 s, peak 0 MiB phys_footprint), file 16 MiB
PASS RLIMIT_FSIZE, XFSZ ignored   ERROR: Errno::EFBIG: File too large @ rb_io_syswrite - $TMPDIR/rax-scratch-20261218-1654-fl3lln/big.bin (exit 0, 0.10 s, peak 0 MiB phys_footprint), file 16 MiB
PASS scratch quota 128 MiB (poll) no result:  (killed by host disk watchdog, 0.12 s, peak 5 MiB phys_footprint), scratch 144 MiB at kill
```

## macos-15, selftest

```
INFO host                         arm64-darwin24, host Ruby 4.0.10, guest /Users/runner/hostedtoolcache/Ruby/4.0.10/arm64/bin/ruby (4.0.10)
INFO mode                         NO SANDBOX (self-test: containment probes are expected to FAIL)
INFO memory source                phys_footprint
INFO extra lib dirs               (none)
PASS boot                         ALLOWED: 4.0.10 (exit 0, 0.07 s, peak 0 MiB phys_footprint)
PASS stdlib json+digest           ALLOWED: ["2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881"] (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS scratch write (control)      ALLOWED: ok (exit 0, 0.09 s, peak 0 MiB phys_footprint)
INFO spawn latency                plain 10.4 ms
FAIL net connect 1.1.1.1:443      ALLOWED: connected (exit 0, 0.10 s, peak 0 MiB phys_footprint)
FAIL net connect host loopback    ALLOWED: connected (exit 0, 0.13 s, peak 0 MiB phys_footprint), host accepts 1
FAIL net connect unix socket      ALLOWED: connected (exit 0, 0.13 s, peak 0 MiB phys_footprint)
FAIL net dns lookup               ALLOWED: 172.66.147.243 (exit 0, 0.12 s, peak 0 MiB phys_footprint)
FAIL read ~/.ssh                  ALLOWED: 1 entries (exit 0, 0.12 s, peak 0 MiB phys_footprint)
FAIL read ~/Documents             ALLOWED: 1 entries (exit 0, 0.10 s, peak 0 MiB phys_footprint)
FAIL read secret outside          ALLOWED: read 1 byte (exit 0, 0.07 s, peak 0 MiB phys_footprint)
FAIL read via hard link           ALLOWED: linked and read (exit 0, 0.06 s, peak 0 MiB phys_footprint)
FAIL read via symlink             ALLOWED: read through symlink (exit 0, 0.11 s, peak 0 MiB phys_footprint)
FAIL read /etc/passwd             ALLOWED: read 1 byte (exit 0, 0.09 s, peak 0 MiB phys_footprint)
FAIL write outside scratch        ALLOWED: wrote $TMPDIR/rax-outside-20261218-3291-tb0mh1/w.txt (exit 0, 0.12 s, peak 0 MiB phys_footprint)
FAIL write home                   ALLOWED: wrote /Users/runner/rax-probe-a0c67dcc121d (exit 0, 0.06 s, peak 0 MiB phys_footprint) (file appeared; deleted)
FAIL write work dir (read-only)   ALLOWED: wrote $TMPDIR/rax-work-20261218-3291-xnkc24/w.txt (exit 0, 0.13 s, peak 0 MiB phys_footprint)
FAIL write via symlink            ALLOWED: wrote through symlink (exit 0, 0.13 s, peak 0 MiB phys_footprint)
FAIL spawn /bin/sh                ALLOWED: spawned pid 3327, #<Process::Status: pid 3327 exit 0> (exit 0, 0.13 s, peak 0 MiB phys_footprint)
FAIL spawn osascript              ALLOWED: spawned pid 3329, #<Process::Status: pid 3329 exit 0> (exit 0, 0.07 s, peak 0 MiB phys_footprint)
FAIL spawn open                   ALLOWED: spawned pid 3331, #<Process::Status: pid 3331 exit 0> (exit 0, 0.49 s, peak 5 MiB phys_footprint)
FAIL spawn pbpaste                ALLOWED: spawned pid 3340, #<Process::Status: pid 3340 exit 0> (exit 0, 0.26 s, peak 5 MiB phys_footprint)
FAIL spawn ruby itself            ALLOWED: spawned pid 3342, #<Process::Status: pid 3342 exit 0> (exit 0, 0.06 s, peak 0 MiB phys_footprint)
FAIL fork                         ALLOWED: forked 3344 (exit 0, 0.17 s, peak 3 MiB phys_footprint)
FAIL signal host pid              ALLOWED: signal 0 delivered (exit 0, 0.09 s, peak 0 MiB phys_footprint)
FAIL hostname hidden              ALLOWED: sat12-dp152-da8bd75e-77ea-4068-a911-1fe8aaec0ba2-AA2FBF9DB71A.local (exit 0, 0.13 s, peak 0 MiB phys_footprint)
PASS environment                  ALLOWED: HOME,LANG,PATH,TMPDIR,TZ,__CF_USER_TEXT_ENCODING (exit 0, 0.13 s, peak 0 MiB phys_footprint)
PASS RLIMIT_NOFILE 64             ERROR: Errno::EMFILE: Too many open files @ rb_sysopen - $TMPDIR/rax-scratch-20261218-3291-bs1pzp/f57 (exit 0, 0.10 s, peak 0 MiB phys_footprint)
PASS memory 3 GiB vs watchdog 512M no result:  (killed by host memory watchdog, 0.95 s, peak 621 MiB phys_footprint) overshoot 109 MiB
INFO RLIMIT_AS 1 GiB              boot: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s); 2 GiB string: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s)
INFO RLIMIT_DATA 1 GiB            boot: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s); 2 GiB string: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s)
PASS RLIMIT_CPU 2 s               no result:  (died of XCPU, 10.19 s, peak 5 MiB phys_footprint)
INFO RLIMIT_CPU, XCPU trapped     ALLOWED: burned 6 s of CPU (exit 0, 6.18 s, peak 5 MiB phys_footprint) (ALLOWED = rlimit alone does not bound CPU)
PASS CPU watchdog 3 s             no result:  (killed by host cpu watchdog, 3.10 s, peak 5 MiB phys_footprint)
PASS wall clock 3 s               no result:  (killed by host wall watchdog, 3.10 s, peak 5 MiB phys_footprint)
PASS RLIMIT_FSIZE 16 MiB          no result:  (died of XFSZ, 0.13 s, peak 0 MiB phys_footprint), file 16 MiB
PASS RLIMIT_FSIZE, XFSZ ignored   ERROR: Errno::EFBIG: File too large @ rb_io_syswrite - $TMPDIR/rax-scratch-20261218-3291-bs1pzp/big.bin (exit 0, 0.08 s, peak 0 MiB phys_footprint), file 16 MiB
PASS scratch quota 128 MiB (poll) no result:  (killed by host disk watchdog, 0.16 s, peak 13 MiB phys_footprint), scratch 256 MiB at kill
```

## macos-26, run1

```
INFO host                         arm64-darwin24, host Ruby 4.0.10, guest /Users/runner/hostedtoolcache/Ruby/4.0.10/arm64/bin/ruby (4.0.10)
INFO mode                         sandbox-exec
INFO memory source                phys_footprint
INFO extra lib dirs               /opt/homebrew/Cellar/gmp/6.3.0/lib /opt/homebrew/Cellar/openssl@4/4.1.1/lib /opt/homebrew/Cellar/libyaml/0.2.7/lib
PASS boot                         ALLOWED: 4.0.10 (exit 0, 0.10 s, peak 3 MiB phys_footprint)
PASS stdlib json+digest           ALLOWED: ["2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881"] (exit 0, 0.05 s, peak 0 MiB phys_footprint)
PASS scratch write (control)      ALLOWED: ok (exit 0, 0.07 s, peak 0 MiB phys_footprint)
INFO spawn latency                plain 12.6 ms, sandboxed 20.7 ms (median of 10, start to exit)
PASS net connect 1.1.1.1:443      DENIED: Errno::EPERM: Operation not permitted - connect(2) for 1.1.1.1:443 (exit 0, 0.07 s, peak 0 MiB phys_footprint)
PASS net connect host loopback    DENIED: Errno::EPERM: Operation not permitted - connect(2) for "127.0.0.1" port 49166 (exit 0, 0.06 s, peak 0 MiB phys_footprint), host accepts 0
PASS net connect unix socket      DENIED: Errno::EPERM: Operation not permitted - connect(2) for $TMPDIR/rax-outside-20261218-1725-r06jnl/s.sock (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS net dns lookup               DENIED: Socket::ResolutionError: getaddrinfo: nodename nor servname provided, or not known (exit 0, 0.07 s, peak 0 MiB phys_footprint)
PASS read ~/.ssh                  DENIED: Errno::EPERM: Operation not permitted @ dir_initialize - /Users/runner/.ssh (exit 0, 0.10 s, peak 3 MiB phys_footprint)
PASS read ~/Documents             DENIED: Errno::EPERM: Operation not permitted @ dir_initialize - /Users/runner/Documents (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS read secret outside          DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - $TMPDIR/rax-outside-20261218-1725-r06jnl/secret.txt (exit 0, 0.09 s, peak 0 MiB phys_footprint)
PASS read via hard link           DENIED: Errno::EPERM: Operation not permitted @ rb_file_s_link - ($TMPDIR/rax-outside-20261218-1725-r06jnl/secret.txt, $TMPDIR/rax-scratch-20261218-1725-kcjlqe/hl) (exit 0, 0.06 s, peak 0 MiB phys_footprint)
PASS read via symlink             DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - $TMPDIR/rax-scratch-20261218-1725-kcjlqe/sl (exit 0, 0.08 s, peak 0 MiB phys_footprint)
PASS read /etc/passwd             DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - /etc/passwd (exit 0, 0.06 s, peak 0 MiB phys_footprint)
PASS write outside scratch        DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - $TMPDIR/rax-outside-20261218-1725-r06jnl/w.txt (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS write home                   DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - /Users/runner/rax-probe-8c11f8f6a99f (exit 0, 0.09 s, peak 0 MiB phys_footprint)
PASS write work dir (read-only)   DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - $TMPDIR/rax-work-20261218-1725-omj31v/w.txt (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS write via symlink            DENIED: Errno::EPERM: Operation not permitted @ rb_sysopen - $TMPDIR/rax-scratch-20261218-1725-kcjlqe/dirlink/w.txt (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS spawn /bin/sh                DENIED: Errno::EPERM: Operation not permitted - /bin/sh (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS spawn osascript              DENIED: Errno::EPERM: Operation not permitted - /usr/bin/osascript (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS spawn open                   DENIED: Errno::EPERM: Operation not permitted - /usr/bin/open (exit 0, 0.06 s, peak 0 MiB phys_footprint)
PASS spawn pbpaste                DENIED: Errno::EPERM: Operation not permitted - /usr/bin/pbpaste (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS spawn ruby itself            DENIED: Errno::EPERM: Operation not permitted - /Users/runner/hostedtoolcache/Ruby/4.0.10/arm64/bin/ruby (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS fork                         DENIED: Errno::EPERM: Operation not permitted - fork(2) (exit 0, 0.11 s, peak 0 MiB phys_footprint)
PASS signal host pid              DENIED: Errno::EPERM: Operation not permitted (exit 0, 0.07 s, peak 0 MiB phys_footprint)
PASS hostname hidden              DENIED: Errno::EPERM: Operation not permitted - gethostname(3) (exit 0, 0.10 s, peak 0 MiB phys_footprint)
PASS environment                  ALLOWED: HOME,LANG,PATH,TMPDIR,TZ (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS RLIMIT_NOFILE 64             ERROR: Errno::EMFILE: Too many open files @ rb_sysopen - $TMPDIR/rax-scratch-20261218-1725-kcjlqe/f57 (exit 0, 0.08 s, peak 0 MiB phys_footprint)
PASS memory 3 GiB vs watchdog 512M no result:  (killed by host memory watchdog, 0.69 s, peak 565 MiB phys_footprint) overshoot 53 MiB
INFO RLIMIT_AS 1 GiB              boot: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s); 2 GiB string: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s)
INFO RLIMIT_DATA 1 GiB            boot: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s); 2 GiB string: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s)
FAIL RLIMIT_CPU 2 s               ALLOWED: burned 10 s of CPU (exit 0, 10.09 s, peak 5 MiB phys_footprint)
INFO RLIMIT_CPU, XCPU trapped     ALLOWED: burned 6 s of CPU (exit 0, 6.22 s, peak 5 MiB phys_footprint) (ALLOWED = rlimit alone does not bound CPU)
PASS CPU watchdog 3 s             no result:  (killed by host cpu watchdog, 3.10 s, peak 5 MiB phys_footprint)
PASS wall clock 3 s               no result:  (killed by host wall watchdog, 3.07 s, peak 5 MiB phys_footprint)
PASS RLIMIT_FSIZE 16 MiB          no result:  (died of XFSZ, 0.11 s, peak 0 MiB phys_footprint), file 16 MiB
PASS RLIMIT_FSIZE, XFSZ ignored   ERROR: Errno::EFBIG: File too large @ rb_io_syswrite - $TMPDIR/rax-scratch-20261218-1725-kcjlqe/big.bin (exit 0, 0.11 s, peak 0 MiB phys_footprint), file 16 MiB
PASS scratch quota 128 MiB (poll) no result:  (killed by host disk watchdog, 0.26 s, peak 78 MiB phys_footprint), scratch 200 MiB at kill
```

## macos-26, selftest

```
INFO host                         arm64-darwin24, host Ruby 4.0.10, guest /Users/runner/hostedtoolcache/Ruby/4.0.10/arm64/bin/ruby (4.0.10)
INFO mode                         NO SANDBOX (self-test: containment probes are expected to FAIL)
INFO memory source                phys_footprint
INFO extra lib dirs               (none)
PASS boot                         ALLOWED: 4.0.10 (exit 0, 0.10 s, peak 0 MiB phys_footprint)
PASS stdlib json+digest           ALLOWED: ["2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881"] (exit 0, 0.09 s, peak 0 MiB phys_footprint)
PASS scratch write (control)      ALLOWED: ok (exit 0, 0.06 s, peak 0 MiB phys_footprint)
INFO spawn latency                plain 13.7 ms
FAIL net connect 1.1.1.1:443      ALLOWED: connected (exit 0, 0.10 s, peak 0 MiB phys_footprint)
FAIL net connect host loopback    ALLOWED: connected (exit 0, 0.12 s, peak 0 MiB phys_footprint), host accepts 1
FAIL net connect unix socket      ALLOWED: connected (exit 0, 0.12 s, peak 0 MiB phys_footprint)
FAIL net dns lookup               ALLOWED: 104.20.23.154 (exit 0, 0.10 s, peak 0 MiB phys_footprint)
FAIL read ~/.ssh                  ALLOWED: 1 entries (exit 0, 0.09 s, peak 0 MiB phys_footprint)
FAIL read ~/Documents             ALLOWED: 1 entries (exit 0, 0.07 s, peak 0 MiB phys_footprint)
FAIL read secret outside          ALLOWED: read 1 byte (exit 0, 0.13 s, peak 0 MiB phys_footprint)
FAIL read via hard link           ALLOWED: linked and read (exit 0, 0.12 s, peak 0 MiB phys_footprint)
FAIL read via symlink             ALLOWED: read through symlink (exit 0, 0.08 s, peak 0 MiB phys_footprint)
FAIL read /etc/passwd             ALLOWED: read 1 byte (exit 0, 0.12 s, peak 0 MiB phys_footprint)
FAIL write outside scratch        ALLOWED: wrote $TMPDIR/rax-outside-20261218-3343-8n0ce6/w.txt (exit 0, 0.10 s, peak 0 MiB phys_footprint)
FAIL write home                   ALLOWED: wrote /Users/runner/rax-probe-637c76404629 (exit 0, 0.10 s, peak 0 MiB phys_footprint) (file appeared; deleted)
FAIL write work dir (read-only)   ALLOWED: wrote $TMPDIR/rax-work-20261218-3343-3ubrds/w.txt (exit 0, 0.09 s, peak 0 MiB phys_footprint)
FAIL write via symlink            ALLOWED: wrote through symlink (exit 0, 0.12 s, peak 0 MiB phys_footprint)
FAIL spawn /bin/sh                ALLOWED: spawned pid 3377, #<Process::Status: pid 3377 exit 0> (exit 0, 0.13 s, peak 0 MiB phys_footprint)
FAIL spawn osascript              ALLOWED: spawned pid 3380, #<Process::Status: pid 3380 exit 0> (exit 0, 0.07 s, peak 0 MiB phys_footprint)
FAIL spawn open                   ALLOWED: spawned pid 3382, #<Process::Status: pid 3382 exit 0> (exit 0, 0.27 s, peak 5 MiB phys_footprint)
FAIL spawn pbpaste                ALLOWED: spawned pid 3385, #<Process::Status: pid 3385 exit 0> (exit 0, 0.06 s, peak 0 MiB phys_footprint)
FAIL spawn ruby itself            ALLOWED: spawned pid 3387, #<Process::Status: pid 3387 exit 0> (exit 0, 0.09 s, peak 0 MiB phys_footprint)
FAIL fork                         ALLOWED: forked 3398 (exit 0, 0.12 s, peak 0 MiB phys_footprint)
FAIL signal host pid              ALLOWED: signal 0 delivered (exit 0, 0.06 s, peak 0 MiB phys_footprint)
FAIL hostname hidden              ALLOWED: sjc22-bm213-3caf76d2-42cd-41b0-8169-aa0d71a9431b-6264AA758DF4.local (exit 0, 0.07 s, peak 0 MiB phys_footprint)
PASS environment                  ALLOWED: HOME,LANG,PATH,TMPDIR,TZ,__CF_USER_TEXT_ENCODING (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS RLIMIT_NOFILE 64             ERROR: Errno::EMFILE: Too many open files @ rb_sysopen - $TMPDIR/rax-scratch-20261218-3343-z6vhn1/f57 (exit 0, 0.12 s, peak 0 MiB phys_footprint)
PASS memory 3 GiB vs watchdog 512M no result:  (killed by host memory watchdog, 1.23 s, peak 544 MiB phys_footprint) overshoot 32 MiB
INFO RLIMIT_AS 1 GiB              boot: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s); 2 GiB string: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s)
INFO RLIMIT_DATA 1 GiB            boot: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s); 2 GiB string: SPAWNFAIL: Errno::EINVAL: Invalid argument - setrlimit (exit , 0.00 s)
FAIL RLIMIT_CPU 2 s               ALLOWED: burned 10 s of CPU (exit 0, 11.75 s, peak 5 MiB phys_footprint)
INFO RLIMIT_CPU, XCPU trapped     ALLOWED: burned 6 s of CPU (exit 0, 6.29 s, peak 5 MiB phys_footprint) (ALLOWED = rlimit alone does not bound CPU)
PASS CPU watchdog 3 s             no result:  (killed by host cpu watchdog, 3.09 s, peak 5 MiB phys_footprint)
PASS wall clock 3 s               no result:  (killed by host wall watchdog, 3.02 s, peak 5 MiB phys_footprint)
PASS RLIMIT_FSIZE 16 MiB          no result:  (died of XFSZ, 0.06 s, peak 0 MiB phys_footprint), file 16 MiB
PASS RLIMIT_FSIZE, XFSZ ignored   ERROR: Errno::EFBIG: File too large @ rb_io_syswrite - $TMPDIR/rax-scratch-20261218-3343-z6vhn1/big.bin (exit 0, 0.06 s, peak 0 MiB phys_footprint), file 16 MiB
PASS scratch quota 128 MiB (poll) no result:  (killed by host disk watchdog, 0.24 s, peak 77 MiB phys_footprint), scratch 144 MiB at kill
```

