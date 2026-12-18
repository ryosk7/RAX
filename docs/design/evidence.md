# RAX design evidence

The measured results `docs/design/rax-design.md` relies on (E1-E7, E9, E10, E12 and E16-E23 measured the old
guest design of D-0005/D-0006 and are kept as its record), and the external sources it cites. Each entry says what was
measured, on what, the result, and the design sections that use it. The original working notes were not carried into
the repository (D-0005); this file is the record the design cites. The steps of the design's Plan rebuild the relevant checks as tests.

## Test environment

Unless an entry says otherwise:

- Host: one Linux 6.14 x86_64 machine, cgroup v2, unprivileged user namespaces enabled, bubblewrap 0.9.0, a user
  systemd instance (`systemd-run --user` available), about 950 mounts in the host's mount table.
- Ruby: CRuby 4.0.7 (`x86_64-linux`, Prism built in) for both host and guest, standard library only, no extra gems.
  RAX is pinned to 4.0.10 since D-0008 (security fixes only over 4.0.7); entries measured on 4.0.10 say so.
- Timings: single machine, single or a few runs, medians where stated; no variance statistics.
- "Spike" means a throw-away prototype written to answer one question; "review" means a script run by a design
  reviewer to check a claim.

---

## E1. Hardened sandbox launch

- **Measured**: launching a CRuby guest as `systemd-run --user --scope -p MemoryMax=512M -p MemorySwapMax=0
  -p TasksMax=64 -- bwrap --unshare-all --unshare-user --disable-userns --die-with-parent --new-session --clearenv
  --cap-drop ALL --hostname sandbox ... --seccomp 9`, with the Ruby install bound read-only at `/opt/ruby`, the
  shared libraries Ruby and its extensions need bound read-only, sized tmpfs at `/tmp` and `/home/agent`, and
  spawn-time rlimits `DATA 1 GiB`, `CPU 30 s`, `NOFILE 64`, `FSIZE 16 MiB`, `CORE 0`.
- **Result**:
  - Inside the guest: pid 2, `CapEff 0`, `CapBnd 0`, `NoNewPrivs 1`, `Seccomp 2` with one filter, hostname
    `sandbox`, cgroup namespace view `0::/`, environment only HOME, PATH, LANG, PWD. The guest runs as the host user's
    own UID inside its user namespace.
  - The scope's cgroup had `memory.max = 536870912`, `pids.max = 64`, `memory.swap.max = 0`. `systemd-run --scope`
    execs bwrap, so the spawned pid is bwrap itself and fds 3, 4 and 9 were inherited.
  - The seccomp program was classic x86_64 BPF generated in Ruby with `Array#pack`: 97 instructions; 42 syscalls
    denied with `EPERM` (ptrace, the mount family and new mount API, kexec, bpf, perf_event_open, keyctl, add_key,
    request_key, unshare, setns, module loading, io_uring, userfaultfd, process_vm_readv/writev,
    open_by_handle_at, personality and others); architecture mismatch `KILL_PROCESS`; x32 `EPERM`; `clone3` `ENOSYS`;
    `clone` with namespace flags `EPERM`; everything else allowed.
  - `--disable-userns` was refused unless `--unshare-user` was given explicitly.
  - The Ruby install is relocatable: bound at `/opt/ruby`, `require "json"`, `"digest"` and `"prism"` worked.
- **Used by**: design 4.12, 8.5, 9.2, 9.3, 9.4, T11.

## E2. Escape probes: hardened versus naive configuration

- **Measured**: one guest snippet running every probe below. Before spawning, the host set a fake secret in its own
  environment and opened a TCP server on 127.0.0.1 and an abstract unix socket. Hardened = E1 (seccomp,
  `--disable-userns`, empty environment for bwrap, cgroup scope). Naive = no seccomp, no `--disable-userns`, the host
  environment passed to bwrap, no cgroup.
- **Result**:

| Probe | Hardened | Naive |
|---|---|---|
| host `~/.ssh` key; guest `.ssh` | ENOENT | ENOENT |
| host home directories and the host Ruby path visible | no (only `/home/agent`) | no |
| `ENV`, `/proc/self/environ` contain the secret | no | no |
| `/proc/1/environ` (bwrap as pid 1) contains the secret | **no** (PATH, XDG_RUNTIME_DIR, DBUS_SESSION_BUS_ADDRESS, INVOCATION_ID only) | **yes, the whole host environment** |
| `/proc/1/cmdline` shows host paths | **yes** with argv form; **none** with `--args <fd>` | yes |
| connect to 1.1.1.1:443 | ENETUNREACH | ENETUNREACH |
| connect to the host's 127.0.0.1 server; host abstract socket | ECONNREFUSED (0 accepts on the host) | ECONNREFUSED |
| session D-Bus socket | ENOENT | ENOENT |
| network interfaces | `lo`, `tunl0` | same |
| write to the host home; to `/opt/ruby` and the driver file | ENOENT; EROFS | same |
| write to `/tmp` | works, invisible on the host | same |
| 20 MiB file with `FSIZE` 16 MiB | the writing child died of signal 25 (SIGXFSZ) | same |
| 6 x 15 MiB into a 64 MiB tmpfs | ENOSPC on the 4th | same |
| open 100 files with `NOFILE` 64 | EMFILE | same |
| processes visible in `/proc` | `1 bwrap`, `2 ruby` | same |
| `kill(0)` / ptrace attach to a host pid | ESRCH / EPERM (seccomp) | ESRCH / ESRCH |
| ptrace pid 1; signal 0 to pid 1 | EPERM; allowed | EPERM; allowed |
| `/proc/self/fd` | 0-4 and Ruby's own eventfd/epoll only | same |
| `spawn("sh")` | ENOENT (no `/bin/sh`) | same |
| start `ruby` as a child | works; the child sees the same sandbox | same |
| `unshare(CLONE_NEWUSER)` from Ruby | EPERM | EINVAL (Ruby is multi-threaded) |
| raw `clone(CLONE_NEWUSER)` child, then `unshare(CLONE_NEWNS)` | clone EPERM | **succeeded: nested userns and a new mount namespace** |
| `clone3` | ENOSYS | EINVAL |
| keyctl / bpf / perf_event_open / io_uring_setup | all EPERM | **keyctl succeeded**; bpf EINVAL, perf EACCES, io_uring EFAULT (all reached the kernel) |
| `/sys`; `/dev` | absent; minimal device set | same |

  Also: binding Ruby at the host's own install path exposed an intermediate `~` directory (and so the user name) inside
  the guest; staging under neutral paths removed it.
- **Used by**: design 5.7, 6.1, 9.1, 9.2, 9.4, 10.1, section 11 (escape-probe suite), S4.

## E3. The fd 3/4 channel and protocol forgery

- **Measured**: JSONL frames on dedicated pipes (fd 3 host to guest, fd 4 guest to host), fd 1/2 captured as data only,
  a 1 MiB line limit and per-receive deadlines on the host; snippets attempting forgery.
- **Result**:
  - Fake protocol lines written to stdout/stderr had no effect.
  - A snippet wrote frames directly with `IO.for_fd(4).syswrite`. The host detected a wrong turn number
    (`turn_end for turn 1 during turn 2`), a wrong sequence number (`seq 7 expected 1`) and a wrong effect count
    (`effects=0 but host saw 1`), each as a protocol violation that aborted the turn.
  - **A forged `turn_end` with the correct turn number was accepted.**
  - Forged requests for tools the policy did not allow caused 0 real tool calls.
  - A buffered `IO#write` on the frame fd was never flushed and never arrived; `syswrite` was required.
  - The 1 MiB line limit was implemented but no oversized frame was sent (untested).
- **Used by**: design 3.2, 5.1, 6.1, 6.3, 6.4, T4.

## E4. Persistence across turns

- **Measured**: 12 turns in one sandboxed guest, with tool calls inside turns, denials and failing tools; separately,
  where the persistent Binding is created.
- **Result**: locals, methods and objects persisted across all 12 turns; a turn could call a tool mid-way and
  continue; a denial surfaced as `ToolDenied` and a failing tool as `ToolError`; state changed before an exception in a
  turn remained afterwards. A Binding created at top level exposed the driver's own local variables to snippets; a
  Binding returned by a dedicated top-level method (`def session_binding = binding`) did not. `Process.pid` was always
  2 inside the pid namespace, and after recovery as well.
- **Used by**: design 5.1, 8.1, 8.5.

## E5. Budgets, aborts and recovery

- **Measured**: each budget exceeded on purpose in the hardened guest, followed by abort, guest restart and journal
  replay; recovery time for sessions of light turns.
- **Result**:

| Case | Result |
|---|---|
| infinite loop, wall-clock budget 3 s | cut at 3010-3013 ms |
| `RLIMIT_CPU` 2 s | SIGKILL at 2002.9 ms of CPU |
| a 2 GiB allocation with `RLIMIT_DATA` 1 GiB | `NoMemoryError` inside the guest; the session continued (the design now aborts such a turn, 8.1, 10.1; not measured) |
| 16 MiB allocations repeated under `MemoryMax` 512 MiB | the kernel OOM killer fired and systemd stopped the scope (`oom-kill`; bwrap saw SIGTERM); after abort and recovery the state hash matched |
| fork bomb (NPROC 32 in the user namespace, TasksMax 64) | `fork` blocked on EAGAIN and the turn stalled; the wall clock cut it at about 3010 ms; same-UID task count rose by 36-69 and returned; 0 processes left |
| `RLIMIT_NPROC` set at spawn | counted all 1078 tasks of the UID on the host; bwrap failed with EAGAIN. Set by the driver inside the user namespace, only the namespace's tasks counted |
| abort while a tool effect had run | the effect really executed and stayed in the journal; replay discarded the turn |
| after any abort | the guest was gone: killing bwrap (pid namespace init) left 0 driver processes |
| recovery, 6 budget cases | state hash after recovery matched in 6 of 6; 0 real tool calls during replay |
| recovery time, 10 / 100 / 1000 light turns | 75.2 / 80.3 / 160.1 ms in total, of which replay 0.6 / 8.8 / 87.7 ms |
| journal size, 1000 turns each returning a large value inline | 2.18 MB |
| scope started with `--collect` | `memory.events` disappeared before it could be read; the OOM evidence was only in the user journal |

- **Used by**: design 4.2, 5.7, 7.6, 8.2, 8.3, 9.4, 10.1, S10, S13.

## E6. Divergence detection by replay

- **Measured**: a 3-turn session was recorded; its journal (JSONL with a plain SHA-256 hash chain and a plain code
  hash, no keys) was then edited and replayed.
- **Result**:

| Edit | Result |
|---|---|
| none | replay OK, 0 real tool calls |
| snippet edited, chain not fixed | fail-stop: hash chain broken |
| snippet edited, chain fixed, code hash stale | fail-stop: code hash mismatch |
| snippet edited consistently: tool arguments differ | fail-stop: request differs |
| ...: an extra effect | fail-stop: extra effect not in the journal |
| ...: fewer effects | fail-stop: effect count differs |
| ...: tools reordered | fail-stop: request differs |
| pure code change, same effects, same outcome (`size` to `length`) | replay OK |
| pure code change, same effects, different outcome | fail-stop: outcome differs |
| recorded tool result edited, chain fixed | fail-stop, but only at the **next** turn, whose outcome used the value |
| unpinned entropy (`Random.urandom`) | fail-stop: request differs |

  Every fail-stop made 0 real tool calls. A hash chain without a key only detects edits that are not recomputed. The
  spike's divergence messages printed argument values (`recorded add([41, 1]) now add([41, 2])`).
- **Used by**: design 7.2, 7.6, 8.3, 8.4, 8.5, S9.

## E7. Overhead

- **Measured**: spawn to `ready` per configuration (n = 10, median); turn latency; tool round trips; host-side handling.
- **Result**: plain process 8.26 ms; bwrap 55.16 ms; + seccomp 55.76 ms; + scope 70.17 ms (p95 78.90 ms); a single
  hardened launch 78.0 ms. Turn latency median 0.02-0.03 ms. A tool round trip across the sandbox 0.020-0.040 ms on the
  guest side; host-side tool handling, including two journal lines, median 0.01 ms (no fsync).
- **Used by**: design 5.8, S4, S7.

## E8. `Ruby::Box` is not a boundary

- **Measured**: Ruby 4.0.7 with `RUBY_BOX=1`; code evaluated inside a `Ruby::Box` against a host-side policy class and
  a host object holding a fake API key.
- **Result**: a monkey patch inside the box did not leak to the main box; but `Ruby::Box.main.eval` from inside the box
  redefined the host's `Policy.allow?` from false to true; `ObjectSpace.each_object` from inside the box found the host
  object and read the secret; `ENV` and the file system were reachable. Same-VM code disabled a host `TracePoint`
  through `ObjectSpace.each_object(TracePoint).each(&:disable)`.
- **Used by**: design 1.2, 12, T12.

## E9. TracePoint cost

- **Measured**: overhead of TracePoint events on a call-heavy workload; the process after disabling `:c_call`.
- **Result**: `:call` x5.5-5.8, `:line` x9.2-9.6, `:c_call` x19-19.7. After `:c_call` had been enabled once and
  disabled, the whole process stayed about 2.3 times slower (2.14 ms to 4.81 ms). Combined with E8, in-guest
  TracePoint auditing is neither cheap nor tamper-proof.
- **Used by**: design 5.1, 12, T12.

## E10. Non-determinism and pins; the `String#hash` seed

- **Measured**: a turn mix using `Time.now`, `rand`, `Array#sample`, `Random.new.rand`, `object_id`, default
  `inspect`, `"abc".hash`, `sort_by(&:hash)`, `tally` order, 200 finalizers with `GC.start`, and `Process.pid`;
  recorded live, replayed in another process, comparing a state hash (SHA-256 over each local's `Marshal.dump`). Pin
  levels: 0 none; 1 `Random.srand` from a journaled seed, seeded `Random.new`, `Time.now` through an effect; 2 adds
  `Process.pid` through an effect and an address-free default `inspect`; 3 adds a deterministic `String#hash`.
- **Result**: levels 0, 1 and 2 each gave a different state hash in 3 of 3 runs (the `#hash`-dependent values always
  differed); level 3 matched in 3 of 3. No way was found to set CRuby's per-process `String#hash` seed from outside
  the process. `object_id` matched when allocation order matched. Hash iteration order is insertion order and was not
  a source of divergence. v1 keeps level 1 only (seed, seeded `Random.new`, `Time.now` as an effect) and adds
  `Process.clock_gettime`, `SecureRandom` and `Random.urandom` as effects; that combination was not measured.
- **Used by**: design 1.2, 5.1, 8.4, 8.5.

## E11. Effects by Fiber suspension

- **Measured**: an in-VM effect layer suspending the snippet's Fiber at each effect, recording and replaying.
- **Result**: live then replay gave equal results with 0 real tool calls; 4 kinds of divergence fail-stopped. A naive
  layer that always called `Fiber.yield` leaked the effect object as a plain value when the effect happened inside
  `Enumerator#next` (the Enumerator's own Fiber received it; nothing was journaled), and raised `FiberError` inside a
  `Thread`; internal iteration (`each`, `to_a`) and `Enumerator::Lazy` were fine. Yielding only from the snippet's root
  Fiber and using a synchronous handler elsewhere journaled all 4 patterns. One effect (proxy, `Data`, SHA-256,
  journal) cost 2.78 us in process; a bare Fiber round trip 0.042 us. To the snippet an effect waiting for approval is
  an ordinary method call.
- **Used by**: design 5.1, 5.6, 5.8.

## E12. Capability proxies

- **Measured**: (spike) `BasicObject` + `method_missing` proxies for host objects across a pipe; (review) the earlier
  design's proxy class having only `inspect` and `method_missing`.
- **Result**: (spike) `repo.class` and `repo.nil?` were sent to the remote side and rejected; `==` fell back to
  identity; a forged handle was rejected by the host; a snippet can enumerate proxies through `ObjectSpace`. Cost per
  call: child process + pipe + JSON 9.40 us, `Ractor::Port` 8.16 us, local call 0.08 us. (review) `to_s`, `hash`,
  `is_a?`, `tap` and `frozen?` failed with a misleading "no capability method" error, and `PP.pp` printed the heap
  address.
- **Used by**: design 5.1, 5.4, 6.3, T7.

## E13. Refinements as capabilities

- **Measured**: capabilities granted through `refine` and `using`.
- **Result**: inside the lexical scope the refined methods were visible through `send`, `method`, `&:sym` and
  `instance_eval`; outside, every form raised `NoMethodError`. But a method defined with `define_method` inside the
  scope carried the capability out, and `eval("using ...")` re-enabled it anywhere. Refined call 62.2 ns, plain call
  69.9 ns (noise). Top-level `eval("using ...")` and top-level `using` in ISeq eval worked (review).
- **Used by**: design 1.2, T12.

## E14. World-view size

- **Measured**: summarizing 8 locals (class, size, short preview) versus their raw `inspect`.
- **Result**: 621 characters versus 735,038 (about 1:1184); built in 4.4 ms.
- **Used by**: design 4.4, 5.1.

## E15. Code intake with Prism (for core-later S1)

- **Measured**: a Prism-based intake gate (parse, cooperative rewrites, re-parse, token normal form, SHA-256); static
  effect extraction; name-based gates; review checks of depth limits and token normalization.
- **Result**: 10 / 50 / 100 / 200 lines took 0.160 / 0.772 / 1.511 / 3.152 ms (200 lines, 10 KB: parse alone 0.69 ms).
  Static extraction missed `x = tools; x.read_file("a")`. A name-based gate let `Kernel.eval` and
  `Object.const_get(:ObjectSpace)` through. Without `scopes:` existing locals parse as method calls. (review)
  `Prism.parse` of nested `[`: n = 7000 (14 KB) worked, n = 10000 (20 KB) raised `SystemStackError`, which is not a
  `StandardError`. (review) A token normal form without newlines made `foo\nbar` and `foo bar` collide.
- **Used by**: design 5.7; the deferred helper (sections 14 and 14.1, S1).

## E16. json and prism versions differ with `--disable-gems`

- **Measured** (review, confirmed again while building the epoch bundle): the versions the same Ruby 4.0.7 loads with
  and without RubyGems.
- **Result**: with RubyGems, prism 1.9.0 and json 2.21.2 (installed gems); with `--disable-gems`, prism 1.8.1 and
  json 2.18.0 (the default gems of the standard library). Hence the epoch bundle with vendored gems and an explicit
  `-I`.
- **Used by**: design 9.2, 7.8 (and S1, done).

## E17. JSON parser edge cases

- **Measured** (review): json 2.21.2 on untrusted input.
- **Result**: `JSON.parse("[1e400]")` returned `[Infinity]` without raising; duplicate object keys silently kept the
  last value; a lone surrogate raised `ParserError`.
- **Used by**: design 6.1, T10.

## E18. Sandbox review findings

- **Measured** (review) on the same configuration shape as E1:
- **Result**:
  - Without `in:` at spawn, the guest's fd 0 was the caller's stdin (`/proc/self/fd/0` pointed at the caller's
    socket).
  - `/proc/self/mountinfo` showed the host paths of bind sources and a block-device name that contains the hostname;
    `/proc/loadavg` showed the host's total thread count.
  - `/` and `/dev` were tmpfs without a size (half of RAM); 20 MiB could be written there.
  - With `--args 8`, bwrap closed fd 8; the guest did not see it.
  - Host settings: `kernel.modules_disabled = 0`, `dev.tty.legacy_tiocsti = 0`, `/dev/vhost-vsock` present.
  - A guest spawned from a Ruby `Thread` that then ended stayed alive for the 50 s observed (`--die-with-parent`
    follows the creating thread); the cause was not investigated.
- **Used by**: design 4.2, 6.1, 9.1, 9.2, 9.3, 9.4.

## E19. Guest runtime facts under `--disable-gems`

- **Measured** (review) on Ruby 4.0.7.
- **Result**: `DidYouMean`, `ErrorHighlight` and `SyntaxSuggest` were undefined until required; an explicit
  `require "did_you_mean"` restored suggestions. Code run through `binding.eval` got no error_highlight location even
  with `RubyVM.keep_script_lines = true`. `Time.parse` raised `NoMethodError` without `require "time"`. Methods defined
  by a top-level `def` were visible inside another module's singleton methods; singleton methods of `main` were not.
  `Fiber.new { eval("Fiber.yield 123") }.resume` returned 123: a snippet's `Fiber.yield` reaches whoever resumed it.
- **Used by**: design 5.1.

## E20. Ruby API behaviour used by the guest

- **Measured**: small scripts on Ruby 4.0.7.
- **Result**: inside `Thread.handle_interrupt(RuntimeError => :never) { ... }` a `Thread#raise` is deferred until the
  block ends. `GC.stat(:total_allocated_objects)` and `GC.stat(:time)` are monotonic, while
  `ObjectSpace.count_objects` decreases after GC. A minimal hand-written `Fiber::Scheduler` crashed with
  `SystemStackError` (believed to be a bug in that scheduler, not in Ruby). `Fiber::Scheduler` does not intercept
  `Time.now` or `rand`. `Marshal.dump` refuses values such as `Proc` and `IO`.
- **Used by**: design 1.3, 5.1, 10.2.

## E21. ruby.wasm and wasm hosts

- **Measured**: ruby.wasm under Node and under wasmtime / wasmtime-rb; a survey of wasm host advisories.
- **Result**: under Node, `system("id")` and `system("exit 3")` both returned `true` with exit status 0 without starting
  anything (only `fd_fdstat_get` was called); a 1 GiB string grew linear memory from 320 to 1344 MiB and host RSS to
  1511 MiB, which never shrank; Node gave no memory limit and no fuel; the default JS bridge is a full escape to the
  host; clocks and randomness could be pinned through imports, and even `String#hash` matched across runs. Under
  wasmtime, fuel gave deterministic cutoffs, but an instance could not be reused after a fuel trap, and the
  distributed wasip1 build had no slot for custom host imports. wasmtime-rb 50.0.0 pins wasmtime 50.0.0, which lacks
  the fixes for two critical and two high advisories published on 2026-12-04 (fixed in 50.0.4 and 51.0.1).
- **Used by**: design 5.7, 12.

## E22. Loading skill code (for core-later S10 and S14)

- **Measured** (review) on Ruby 4.0.7.
- **Result**: `Module#set_temporary_name` on a named module (`Skills::FetchIssue`) raised
  `RuntimeError: can't change permanent name`. Code run through `RubyVM::InstructionSequence` eval
  (`load_from_binary(bin).eval`) did not appear in `$LOADED_FEATURES` (it stayed an empty array), so a later `require`
  of the same file would define it a second time. Top-level `using` worked under ISeq eval (also in E13).
- **Used by**: design 14.1 (S10, S14).

## E23. `Timeout` inside the VM

- **Measured** (spike, the same run as E9): `Timeout.timeout(0.05)` around an infinite Ruby loop and around one long C
  operation, `(3**5_000_000).to_s`.
- **Result**: on the loop, `Timeout::Error` came after 102.3 ms and 101.9 ms (two runs), about twice the 50 ms asked.
  The C operation, which took 16,349.9 ms without `Timeout`, was interrupted after 245.1 ms and 314.7 ms (two runs).
  The wrapper's own overhead was within noise (x0.99). Whether other C functions check for interrupts was not tested.
  An in-guest cutoff therefore lands at a timing-dependent point.
- **Used by**: design 10.2.

## E24. Ractor is not a security boundary (Ruby 4.0.7)

- **Measured** (Ruby 4 API survey, 2026-12-18; scripts s2_ractor_isolation.rb, s2b_ractor_escape.rb, s2c_procmem.rb,
  s2d_ractor_tp_box.rb in the session scratchpad, not kept): the main Ractor held an unshared secret built at run time,
  a policy class `Policy.allow? => false`, an enabled TracePoint and an environment variable; code in a new Ractor
  tried to reach them.
- **Result**: blocked: constants referring to main's unshareable objects (`Ractor::IsolationError`), `Ractor.main[:k]`,
  `ObjectSpace._id2ref`, `ObjectSpace.each_object` (it saw none of main's objects), `Fiddle.dlopen`
  (`Ractor::UnsafeError`). Not blocked: `eval("def Policy.allow?(_) = true")` changed main's decision;
  `Kernel.prepend` applied to every Ractor; `ENV` writes were visible to main; `File` reads and writes, backticks and
  `spawn`, `Process.kill` and, with `RUBY_BOX=1`, `Ruby::Box.main.eval` worked; reading `/proc/self/mem` recovered the
  secret only main held. Ruby 4.1's class-ownership rule (#22226) is expected to stop the method rewrite only.
- **Used by**: design 9.1, 12.

## E25. `error_highlight` and eval'd code

- **Measured** (the same survey, script s4/s4b): failing calls in code run by `binding.eval`, `Kernel#eval` and
  `RubyVM::InstructionSequence.compile_prism(...).eval`, with and without `RubyVM.keep_script_lines = true`.
- **Result**: no caret or code excerpt in any form; code loaded from a file showed them. The failing call node could
  still be found with `RubyVM::AbstractSyntaxTree.node_id_for_backtrace_location` and Prism's `node_id`.
- **Used by**: design 5.5.

## E26. A hand-written Fiber scheduler aborted the VM

- **Measured** (the same survey, script s3d): `Thread.new {}.join` inside a Fiber under a minimal hand-written
  `Fiber::Scheduler`.
- **Result**: the VM aborted with `[BUG] pthread_mutex_lock: Invalid argument` in 3 runs of 3. The cause was not
  found. Separately, a `blocking_operation_wait` hook that called the work inside a non-blocking Fiber recursed into
  `SystemStackError`; wrapping it in `Fiber.blocking` fixed that.
- **Used by**: design 4.2, 9.3.

## E27. Prism diagnostics and an allowlist check

- **Measured** (the same survey, script s4; rechecked on Ruby 4.0.10 on 2026-12-18): `Prism.parse` errors on broken
  snippets, and a deny-by-default check of node types and receiver/method pairs.
- **Result**: errors come as structured records with messages such as "expected an expression after `=`" and
  locations. The check rejected `ConstantReadNode`, `XStringNode`, `DefNode` (in that experiment) and calls to `eval`;
  200 lines took 0.78 ms. `DidYouMean::SpellChecker.new(dictionary: %w[list read write]).correct("lst")` gave
  `["list"]`. `Regexp.timeout=` and `Regexp.linear_time?` exist on 4.0.10.
- **Used by**: design 5.1, 5.4, 5.5.

## E28. Worst cases of the RAX Script budgets (Ruby 4.0.10)

- **Measured** (2026-12-18, `bench/script_budgets.rb`, two runs, each case inside a Fiber; the table is the second run; default `Rax::Script::Limits`:
  1,000,000 steps, 8,192 integer bits, 1 MiB strings, 100,000 elements, 64 MiB allocated, 1,000,000 weighed nodes,
  depth 100): snippets written to exhaust each budget.
- **Result**: every case stopped with `BudgetExceeded` at its cap. Wall time and RSS growth per case:

```
case                                     status        steps        ms    RSS +MB  stopped by
steps: empty loop                        budget      1000001     517.4        0.0  step budget of 1000000 exceeded (BudgetExceeded)
steps: arithmetic loop                   budget      1000001     312.8        0.3  step budget of 1000000 exceeded (BudgetExceeded)
steps: block iteration                   budget      1000001     341.5        0.1  step budget of 1000000 exceeded (BudgetExceeded)
steps: nested iterators                  budget      1000001     452.4        0.0  step budget of 1000000 exceeded (BudgetExceeded)
int bits: squaring                       budget           96       0.2        0.0  an Integer result of bits of 12986 beyond the limit of 8192 (BudgetExc
int bits: power                          budget           28       0.1        0.0  an Integer result of bits of 9510 beyond the limit of 8192 (BudgetExce
string bytes: doubling                   budget        65686       0.7        1.0  a String of bytes of 2097152 beyond the limit of 1048576 (BudgetExceed
alloc: copies of a big string            budget      1000585       0.8        0.9  step budget of 1000000 exceeded (BudgetExceeded)
alloc: arrays                            budget         2188      32.6       61.6  allocated bytes of 67207064 beyond the limit of 67108864 (BudgetExceed
collection: push loop                    budget       600011     206.9        0.6  a collection of length of 100001 beyond the limit of 100000 (BudgetExc
value nodes: shared nesting compare      budget          414     119.8        0.9  a value of more than 1000000 elements (counting shared ones each time)
value nodes: sort of nested              budget        10016      30.5        0.2  a value of more than 1000000 elements (counting shared ones each time)
format: wide                             budget          677      19.1       26.7  allocated bytes of 67502992 beyond the limit of 67108864 (BudgetExceed
regexp: scan big string                  budget        15640       0.2        0.0  an Array of length of 1000000 beyond the limit of 100000 (BudgetExceed
gsub: big replacement                    budget         2713      31.0       37.0  allocated bytes of 67502552 beyond the limit of 67108864 (BudgetExceed
inspect: big nested value                budget          281     308.5       45.1  allocated bytes of 67277595 beyond the limit of 67108864 (BudgetExceed
join: big                                budget       136421      19.0        0.2  allocated bytes of 68078147 beyond the limit of 67108864 (BudgetExceed
sort_by: big                             budget      1700015       0.9        0.0  step budget of 1000000 exceeded (BudgetExceeded)
```

  The slowest took 0.5 s here and 1.2 s in the first run (step-bound loops); the largest memory growth was about
  62 MB (the allocated-bytes cap). One machine, two runs; no variance statistics.
- **Used by**: design 5.6.

## E29. How deep RAX Script can recurse inside a Fiber (Ruby 4.0.10)

- **Measured** (2026-12-18, one machine, scripts in the S7 session): a recursive RAX function through several block
  methods, run inside `Fiber.new { ... }.resume` with `max_eval_depth` raised, searched for the deepest call that
  completes. With the default Fiber stacks, the evaluation depth reached before `SystemStackError` was 259 (plain
  recursion), 239 (`map`), 223 (`each_with_object`), 207 (`flat_map` with an inner `map`). With
  `RUBY_FIBER_VM_STACK_SIZE=1048576` it rose to 587-961; with `RUBY_FIBER_MACHINE_STACK_SIZE=4194304` it did not
  change, so the VM stack (128 KiB by default for a Fiber) is the binding limit. Over every block-taking method of
  the S5 tables, the lowest depth at which a Fiber overflowed was 180 (`count` and `sum`, which RAX implements).
- **Used by**: design 5.6 (`max_eval_depth` 128) and `test/core/script_functions_test.rb`, which runs every
  block-taking method at the default inside a Fiber.

## E30. S9: RAX against JSON tool calling on a local model

- **Measured** (2026-12-18, `experiments/s9`, protocol fixed before the first run in `experiments/s9/PROTOCOL.md`):
  12 tasks with oracles written by an independent agent; the local llama.cpp server's Qwen3.8-27B (Q4), temperature 0,
  thinking off, at most 10 model calls a task; one run per arm unless stated.
  - Run 1 (the conventions as designed): RAX 0/12. The model never wrote the fenced block: it answered with bare Ruby
    (4), with its own `<turn><code>` wrapper copied from the observation format (5), or with its chat template's
    `<tool_call>` syntax (3). The Ruby inside was mostly right. Send-back criterion 2, class "output format".
  - Run 2 (an example reply added to the conventions, nothing else changed): RAX 11/12, 37 model calls, 46,730 input
    and 3,270 output tokens; JSON tool calling 10/12, 43 calls, 48,206 input and 3,187 output tokens. RAX used 2.7%
    fewer tokens and 14% fewer model calls. No turn ended `unsupported`; 6 of 37 turns failed: `sort_by!` missing from
    the subset (3), a wrong argument count that Ruby rejects too (1), a local variable named like a capability
    (`notes = notes.list`) (1), and reuse of a variable from a failed turn, whose changes are dropped (1). RAX's one task
    failure wrote the wrong file name; the baseline's two failures were wrong totals. Replay divergences: 0 over every
    RAX session. The server's cached-input count was 37,726 for RAX and 43,186 for JSON.
  - Run 3 (the full stack after S12, with `sort!`, `sort_by!`, `reverse!`): RAX 11/12, 36 calls, 46,293 input and
    2,409 output tokens (48,702), 2 failed turns, both model errors; a second baseline run gave the same numbers as
    the first (10/12, 51,393 tokens), apart from one server error on t12 (its tool-call arguments were not JSON),
    which was run again. RAX: 5.2% fewer tokens, 16% fewer model calls.
  - Caveats: one model and 12 tasks. The margin is small and task-dependent (t10: 12,440 RAX against 5,224 JSON input
    tokens, because the observations carried the data). Results: `experiments/s9/results.md`.
- **Used by**: design 6.2 (the example reply in the conventions), 5.4 (`sort!`, `sort_by!`, `reverse!` added to Array),
  the S9 entry of the roadmap.

## Not measured

- Tree-digest (`Rax::TreeDigest`) timing: no measurement was recorded. [unverified]
- Every item marked [unverified] in the design, including the deterministic scheduler, cgroup freeze in a user scope,
  the socket and ioctl seccomp filters, `--remount-ro /`, tmpfs `noexec`, the keyed-digest forms of E6, and protocol
  fuzzing.
- The D-0006 restorations: v1's pin set (8.5), the core's stdout/stderr digests and output drain (6.1), the world view's
  roots, safe printer and `fp` and their cost (4.4), the `(n, sum)` anchor and its fsync cost (7.2), the egress
  registration check (4.7), and the terminal sanitizer with its prompt reset (4.9).
- The second-review revisions: the journal open order and `tail_truncated` before any append (7.2), the pending rules
  without duplicate recovery records (7.7), host-file confinement with `openat2` or its fallback (4.7), Struct and Data
  members in `fp` (4.4), `NoMemoryError` as an abort (8.1), the turn wall clock without effect and approval time and
  the effect-time cap (8.1, 10.1), the labelled `K_digest` inputs (7.4), the core's fd 2 log (4.9), and S3's
  confinement, oracles and baseline arm (13).
- The traceability-audit restorations: the address-free default `inspect`/`to_s` pin (8.5), `guest_runtime_digest` in
  P1 (6.3), no redirects in the transport and adapters (4.3.3, 4.7), and the proxy's local `methods` (5.4).

---

## Sources

Documentation and standards:

- Anthropic, Claude API documentation: prompt caching -
  https://platform.claude.com/docs/en/build-with-claude/prompt-caching ; extended thinking, tool use, streaming,
  OpenAI SDK compatibility, and "Mitigate jailbreaks and prompt injections" (same documentation site).
- Anthropic engineering, Advanced tool use (Tool Search, programmatic tool calling) -
  https://www.anthropic.com/engineering/advanced-tool-use
- Anthropic engineering, Code execution with MCP - https://www.anthropic.com/engineering/code-execution-with-mcp
- Anthropic engineering, Equipping agents for the real world with Agent Skills -
  https://www.anthropic.com/engineering/equipping-agents-for-the-real-world-with-agent-skills
- Cloudflare, Code Mode MCP - https://blog.cloudflare.com/code-mode-mcp/
- Manus, Context Engineering for AI Agents -
  https://manus.im/blog/Context-Engineering-for-AI-Agents-Lessons-from-Building-Manus
- Ruby: `Ruby::Box` - https://docs.ruby-lang.org/en/4.0/Ruby/Box.html ; `Fiber::Scheduler` -
  https://docs.ruby-lang.org/en/master/Fiber/Scheduler.html ; `RubyVM::InstructionSequence` -
  https://docs.ruby-lang.org/en/4.0/RubyVM/InstructionSequence.html ; NEWS for 4.0 and 4.1 -
  https://github.com/ruby/ruby/blob/master/doc/NEWS/NEWS-4.0.0.md , https://github.com/ruby/ruby/blob/master/NEWS.md
- RFC 8785, JSON Canonicalization Scheme (JCS).
- Linux man pages: prctl(2) (`PR_SET_PDEATHSIG`), fsync(2) (writeback error reporting); the kernel's Yama LSM
  documentation (`ptrace_scope`).
- bubblewrap, seccomp-tools, libseccomp (project documentation).

Durable execution, agents and security:

- Temporal Ruby SDK (deterministic Fiber scheduler, replay) - https://github.com/temporalio/sdk-ruby ;
  https://temporal.io/blog/temporal-ruby-crash-proof-fibers.md
- CodeAct, "Executable Code Actions Elicit Better LLM Agents", ICML 2024 - https://arxiv.org/abs/2402.01030
- AgentSpec, "Customizable Runtime Enforcement for Safe and Reliable LLM Agents", ICSE 2026 -
  https://arxiv.org/abs/2503.18666
- CaMeL (capabilities and provenance outside the LLM) - https://arxiv.org/abs/2503.18813
- State-Transfer Auditing (hash-chained audit of state transfers) - https://arxiv.org/abs/2611.23346
- Harnas (language-neutral event-log specification) - https://github.com/Tedo-ai/harnas
- NVIDIA NeMo OO-Agents (NOOA) - https://github.com/NVIDIA-NeMo/labs-OO-Agents
- Kawahara and Kameyama, one-shot effects by coroutine translation, TFP 2020 -
  https://www.logic.cs.tsukuba.ac.jp/~sat/pdf/tfp2020.pdf
- AgentDojo (prompt-injection benchmark); Agents Rule of Two; FIDES; Progent (cited for the deferred evaluation;
  no URLs recorded in the research notes).

Ruby agent projects and libraries compared:

- RubyLLM - https://github.com/crmne/ruby_llm ; its code execution - https://rubyllm.com/code-execution/
- ruby_llm-code_mode - https://github.com/juneira/ruby_llm-code_mode ; SecurityBox -
  https://github.com/juneira/security_box
- Gemlings - https://github.com/khasinski/gemlings ; Enclave - https://github.com/rubymonolith/enclave ;
  Omakase - https://github.com/esshka/omakase
- ruby.wasm - https://github.com/ruby/ruby.wasm ; wasmtime-rb - https://github.com/bytecodealliance/wasmtime-rb

wasm host advisories:

- wasmtime security advisories - https://github.com/bytecodealliance/wasmtime/security/advisories (including
  GHSA-pv4f-cfmc-gph7, fuel amplification) ; wasmtime-rb advisories -
  https://github.com/bytecodealliance/wasmtime-rb/security/advisories ; Bytecode Alliance on 2026 advisories -
  https://bytecodealliance.org/articles/wasmtime-security-advisories
