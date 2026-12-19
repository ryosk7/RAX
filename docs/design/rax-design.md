# RAX (Ruby Agent Execution): design

RAX gives an LLM agent a real CRuby to think in. Inside Claude Code, Claude gets one tool that runs Ruby in a
persistent session of CRuby 4.0.10. The session belongs to the project and survives across Claude Code sessions.
Claude keeps its working notes there as Ruby values and methods instead of Markdown files. It processes files and
data in Ruby and brings back only what it needs into its context. The Ruby runs in a separate process that the
operating system contains: it can read the project and write its own scratch directory, and nothing else. The person
keeps using Claude Code as usual; the plugin starts by itself.

This document replaces the design of D-0007 to D-0009 (a Ruby-subset interpreter in the harness process, with a
Fiber effect handler as the trusted centre). It follows D-0010, D-0011, D-0012, D-0015, D-0016 and D-0017.

## 0. Decisions and evidence

### 0.1 Binding decisions (the files in `docs/decisions/` are authoritative)

| Decision | What it fixes here |
|---|---|
| D-0007 | No LLM provider API keys. |
| D-0008 | Ruby is pinned to 4.0.10 (security fixes). Its subset interpreter is superseded by D-0011. |
| D-0010 | The front is Claude Code: one plugin (MCP server, hooks, skill) that starts by itself. Claude's working notes become Ruby state that survives across sessions. RAX's own loop with a local model stays, as a standalone front and as the baseline for measurements. |
| D-0011 | The LLM's Ruby is run by CRuby itself: the full language and standard library, never an interpreted subset. |
| D-0012 | macOS is supported, verified on macOS, not inferred from Linux. |
| D-0015 | The guest runs without a JIT. The time spent running Ruby is recorded every turn. |
| D-0016 | macOS is verified on GitHub Actions macOS runners. |
| D-0019 | RAX's own loop is the harness again; Claude is one of its models, through `claude -p` with no tools (no API key). The plugin stays as a way in from Claude Code. G5 is measured as RAX with Claude against Claude Code alone. Supersedes D-0010's "the front is Claude Code". |
| D-0024 | The LLM's Ruby may edit project files (journaled, undoable); `Ruby::Box`, patched where needed, is to be the boundary; `rax run` and its model clients are removed; MCP is not the direction. The next design is `rax-next.md`; this document describes what is built until it replaces it. |
| D-0021 | The LLM's knowledge lives in the project as Ruby: `.rax/*.rb`, the one place in the project the guest can write, loaded in name order into every new guest. Replaces D-0020's apply step. C7 is accepted by a real `claude -p --plugin-dir` session (D-0020). |
| D-0017 | A failed turn keeps its changes. The guest reads the project read-only, writes only its scratch directory, has no network. Values Marshal refuses are reported and dropped on restore; definitions are restored by running their code again; no full replay. One session per project. Exact replay verification is dropped. |

Still in force from earlier decisions: one user, no multi-tenancy (D-0009); value is measured by cost in tokens
first, then success rate (D-0009).

### 0.2 Evidence legend

- [measured: En] an entry in `docs/design/evidence.md` (E1-E30; most measured the older designs; the facts about
  CRuby still hold).
- [measured: Xn] an experiment in `docs/research/cruby-harness-features.md` (Ruby 4.0.10, Linux).
- [measured: linux probe] `experiments/linux/RESULTS.md`; [measured: macos probe] `experiments/macos/RESULTS.md`
  (macOS 15.8.3 and 26.7.3 on GitHub Actions).
- [docs: ...] a primary source. [inference] a design judgement that a step of the plan (section 16) turns into a
  test or a measurement. [unverified] needed, not yet checked.

## 1. Scope

### 1.1 How it is used

1. The person installs the plugin once (section 10.5). Nothing else changes in how they use Claude Code.
2. When a Claude Code session starts in a project, a hook tells Claude in a few lines what the project's Ruby
   session already holds (names, kinds, sizes), if anything.
3. Claude calls the `ruby` tool with code. RAX runs it in the project's session and returns a compact observation:
   the value, the output, the error with its location, what the turn defined, and which values will not survive a
   restart.
4. Locals, methods, classes and constants stay for the next call, and for the next Claude Code session in the same
   project.

### 1.2 Goals

| # | Goal | Checked by |
|---|---|---|
| G1 | Claude runs CRuby 4.0.10 through one tool, in a persistent per-project session, with no setup beyond the plugin install. | C4, C7 |
| G2 | The guest reads the project, writes only its scratch directory and the project's `.rax`, reaches no network, starts no process, and is bounded in time, memory and disk, on Linux and macOS. When containment cannot be set up, nothing runs. | C2, C3 |
| G3 | The session survives the guest, the MCP server and Claude Code: definitions always, values whenever Marshal can dump them. Every loss is reported to Claude, never silent. | C6 |
| G4 | Every turn returns a compact observation: data stays in Ruby, and only what Claude asks for reaches its context. | C5 |
| G5 | **The central claim, measured:** with Ruby as the harness (the model acts only by writing Ruby), the same tasks cost fewer tokens than with JSON tool calling or with Claude Code alone, at no worse success rate (D-0019). | C8, C10 |
| G6 | RAX's own loop drives a model over the same guest and session store: a local model through an OpenAI-compatible server, or Claude through `claude -p` (D-0010, D-0019). | C8, C10 |

### 1.3 Non-goals

- Writing project files from Ruby outside `.rax`, network access from Ruby, starting processes from Ruby (D-0017,
  D-0021). Claude Code's own tools do those, under Claude Code's permissions.
- Capabilities that let the guest call back into the host (an LLM call, a web fetch). The wire has room for them
  (section 6.4); none is in this design.
- Exact replay of a session; fork and rewind of sessions.
- Isolation of untrusted Ruby inside one VM: measured not to exist [measured: E8, E24]. The boundary is the process.
- A JIT (D-0015). Windows as a host. Several users.

## 2. Glossary

- **Host**: the trusted Ruby 4.0.10 process `rax`. As `rax mcp` it is the MCP server Claude Code starts; as
  `rax run` it is the standalone loop. It owns the session store and the guest.
- **Guest**: the CRuby 4.0.10 process that runs the LLM's code, inside the platform's containment (section 5).
- **Driver**: the small Ruby program the guest loads first; it speaks the wire protocol and runs turns.
- **Turn**: one tool call: one piece of Ruby code run against the session.
- **Session**: the guest's live state (the top-level binding's locals, methods, classes, constants, main's ivars)
  plus its record on disk. One per project.
- **Project**: the git top level of the directory Claude Code runs in, or that directory when it is not in git.
- **Snapshot**: the Marshal dump of the session's values after a turn, made and loaded only inside guests.
- **Definition statement**: a top-level statement of a turn that defines code (section 8.4); restore runs these again.
- **Observation**: the text the tool returns to Claude for one turn.

## 3. Architecture

### 3.1 Components

```
Claude Code ──stdio JSON-RPC (MCP)──> host: rax mcp (Ruby 4.0.10, trusted, the person's rights)
  hooks: SessionStart ─> rax hook        │ Prism: syntax check, definition statements, error highlight
                                         │ session store: journal, blobs, snapshots, index, lock
                                         │ watchdogs: wall clock, memory, scratch quota
                                         │
                                         │ fd 3 (host -> guest), fd 4 (guest -> host): JSON lines
                                         │ fd 1, fd 2: the guest's output, drained by the host
                                         v
                    guest: CRuby 4.0.10, no JIT, --disable-gems, under bwrap + seccomp + a systemd scope
                           (Linux) or sandbox-exec (macOS)
                      driver: wire, turn runner, definition hooks, soft budget, Marshal snapshots
                      TOPLEVEL_BINDING: the LLM's locals, methods, classes, constants
                      reads: the project (read-only), the Ruby install; writes: scratch only
```

### 3.2 Trust boundaries

| Boundary | Trusted side | Untrusted side | What crosses |
|---|---|---|---|
| B1 the guest | the host | the LLM's code, everything it computes, the driver once LLM code has run, snapshots | code and limits in; JSON frames, output bytes and snapshot bytes out, each size-capped |
| B2 the project | - | file contents (may carry prompt injection) | read-only, into the guest |
| B3 Claude Code | Claude Code's permission system | Claude's tool calls | MCP requests in; observations out |

The guest is untrusted as a whole: once the LLM's code has run, it can patch the driver. The host therefore never
evaluates, `Marshal.load`s or `send`s anything the guest produced. It parses JSON frames with size caps and treats
every field as data (section 11).

### 3.3 One tool call

1. Claude Code sends `tools/call` for `ruby` with `code`.
2. The host parses the code with Prism. A syntax error returns Prism's diagnostics; the guest is not touched and no
   turn is recorded as run.
3. The host makes sure the guest is running and restored (section 8.5), journals `turn_begin` with the code blob,
   and sends `run` on fd 3 with the turn number and limits.
4. The driver evaluates the code in `TOPLEVEL_BINDING` as `turn-NNNN.rb`, line 1, under the soft wall-clock budget,
   with the definition hooks on. It then renders the value, collects the changes, dumps the snapshot and replies on
   fd 4.
5. The host drains fd 1 and 2 to the end and stores the output, the value, the error, the changes and the snapshot.
   It journals `turn_end`, rewrites the index and returns the observation (section 7.4).
6. If the guest dies or breaks a limit instead (section 7.3), the host kills it, journals `turn_killed`, starts a
   new guest restored to the end of the previous turn, and says so in the observation.

## 4. CRuby features and the harness functions they serve

Each harness function is done by CRuby's own machinery where possible. The host does only what must not trust the
guest. The details and measurements are in `docs/research/cruby-harness-features.md` (its sections in brackets).

| Harness function | CRuby feature | How | Evidence |
|---|---|---|---|
| Persistent state | one `TOPLEVEL_BINDING`, `Binding#eval(code, "turn-NNNN.rb", 1)` | script semantics: a top-level `def` is a private method of `Object`, classes are top-level constants; the driver file has no top-level locals | X4, E4 [1] |
| Map code to turns | `source_location`, `const_source_location`, the eval file name | every definition and backtrace frame names its turn | X4, X1 [1] |
| What a turn defined | `method_added`, `singleton_method_added`, `const_added`; diffs of locals, constants, `Object` methods and main's ivars | the hooks catch `define_method` and `eval("def ...")`; the diffs catch what an LLM-defined hook hides | X7 [4] |
| Syntax check, definition statements | Prism (host) | 0.13 ms parse; structured diagnostics; top-level statement kinds | X7, E27 [4, 6] |
| Values across restarts | `Marshal`, name by name | 32 of 50 common kinds round-trip; the rest are reported (D-0017) | X2, X5 [2a] |
| Restore of code | the turn's definition statements, run again in turn order | classes exist before the values that need them are loaded | X2 [2] |
| Errors the LLM can fix | `detailed_message`, `did_you_mean`, `RubyVM::AbstractSyntaxTree.node_id_for_backtrace_location`, `ErrorHighlight.spot(prism_node)` | the host turns the node id into a caret line on the journaled source | X1, E25 [6] |
| Warnings | a `Warning.warn` override in the driver | returned in the observation | [6] |
| Soft time budget | a watchdog `Thread` calling `Thread#raise`; `Thread.handle_interrupt` around the driver's critical sections | the turn ends with `Rax::TurnTimeout` and the session lives | E20, E23 [5] |
| ReDoS guard | `Regexp.timeout=` | set at boot | E27 [5] |
| Allocation report | the `GC.stat(:total_allocated_objects)` delta | per turn, reported, not enforced | X7 [4] |
| Fast boot | `--disable-gems`, a `-I` list of bundled gems, an ISeq cache through `RubyVM::InstructionSequence.load_iseq` | 6 ms bare boot; stdlib boot halved by the cache | X9, X10, X15 [7] |
| A protocol robust to monkey patches | `UnboundMethod#bind_call` on methods captured at boot | the driver's own I/O and dumping ignore the LLM's patches | [8, inference] |
| Concurrency for the LLM | `Thread`, `Ractor` | allowed; the harness builds on neither | X12 [9] |
| Libraries | json, set, date, time, pp, stringio, strscan, digest preloaded; csv, bigdecimal, base64 and others on `-I` | `require "csv"` works without RubyGems | X14, X15 [10] |

Not used, and why:

- a JIT (D-0015);
- `Ruby::Box`: experimental, breaks Marshal of boxed classes, no security [X11];
- refinements and `BasicObject` proxies (E12, E13);
- Fiber suspension for effects (E11) and `Fiber::Scheduler` (E26);
- TracePoint: costly and tamperable (E8, E9);
- `ObjectSpace` walks per turn (X7);
- `fork` per turn (D-0017);
- pins of `Time` and `Random`: there is no full replay (D-0017);
- `ObjectSpace.dump_all` and CRIU: the first cannot be restored, the second does not exist on macOS.

## 5. The guest and its containment

### 5.1 The contract, on every platform

| Property | Linux | macOS |
|---|---|---|
| Project | bound read-only at its real path | `file-read*` of its real path |
| Scratch | `$STORE/scratch` bound read-write at its real path | `file-read*` and `file-write*` of its real path |
| Knowledge (D-0021) | the project's `.rax` bound read-write at its real path, over the read-only project; the host creates it and refuses to start when it is not a real directory; a link inside it reaches only what the guest can already write | `file-read*` and `file-write*` of its real path |
| Ruby install and its libraries | bound read-only (the prefix at `/opt/ruby`, each `.so` that ldd lists) | read of the prefix; metadata of every path component of each linked dylib; `file-read-data` of `/` only, for dyld [measured: macos probe] |
| Anything else | absent (ENOENT) | denied (EPERM) |
| Network | none: its own network namespace | `network*` denied |
| Processes | `fork`, `vfork` and non-thread `clone` denied by seccomp; threads work | `process-fork` and `process-exec` denied |
| Environment | `HOME` and `TMPDIR` = scratch, `PATH`, `LANG=C.UTF-8`, `TZ` from the host; bwrap adds `PWD` | the same, without `PWD` |
| Working directory | the project | the project |
| Memory | cgroup `MemoryMax` (kernel OOM kill) | the host watchdog on `phys_footprint`, 50 ms poll |
| Wall clock | soft (driver) and hard (host kill) | the same |
| Scratch quota | the host poll, plus `RLIMIT_FSIZE` | the same |
| Open files, tasks | `RLIMIT_NOFILE`; `TasksMax` | `RLIMIT_NOFILE`; no fork, threads bounded only by memory [inference] |
| The host dies | `--die-with-parent` | the driver exits on EOF of fd 3; the host kills the process group on exit |
| Inherited descriptors | fds 0-4 only (`close_others`) | the same |

The project and scratch keep their real paths, so that the paths in Ruby's results are the paths Claude uses with
its other tools.

### 5.2 Linux

The launch is the one the Linux probe measured [measured: linux probe], with the project and scratch binds added:

```
systemd-run --user --scope --quiet --unit rax-<id>-<n> -p MemoryMax=<m> -p MemorySwapMax=0 -p TasksMax=<t> --
  env -i bwrap --args 9 -- /opt/ruby/bin/ruby --disable-gems <-I list> /rax/driver.rb
```

- bwrap options come from fd 9: `--unshare-all --unshare-user --disable-userns --die-with-parent --new-session
  --clearenv --cap-drop ALL --hostname sandbox`, the binds of 5.1, the driver directory read-only at `/rax`,
  `--dev /dev`, `--proc /proc`, `--remount-ro /`, `--seccomp 10`.
- Host spawn options: `unsetenv_others`, `close_others`, `chdir` to the project, the wire pipes, `pgroup: true`,
  and the rlimits `NOFILE`, `CORE 0` and `FSIZE`. Without `close_others`, macOS guests inherited four of the host's
  descriptors [measured: macOS CI].
- Every guest is spawned by one host thread that lives as long as the host: bwrap's `--die-with-parent`
  (`PR_SET_PDEATHSIG`) fires when the spawning *thread* exits, which killed guests started by the MCP server's
  warm-up thread [measured].
- The scope is not `--collect`ed: after an OOM kill its cgroup may already be gone when the host sees the guest
  exit, and the unit's `Result=oom-kill` is what tells the host that memory was the cause [measured]. The host
  resets the unit when the guest is gone.
- `/usr/share/zoneinfo` is bound read-only, so `TZ` names a zone the guest can load.
- Seccomp: the probe's 89-instruction denylist (69 syscalls, fork, namespace clones, `TIOCSTI`), generated in Ruby.
  An allowlist breaks arbitrary Ruby, so it stays a candidate for later [measured: linux probe].
- The host watchdog polls the scope's cgroup every 50 ms and kills with `cgroup.kill`; the kernel limits act first.
- Requirements: bubblewrap, unprivileged user namespaces, and a systemd user instance with cgroup delegation. Where
  AppArmor restricts unprivileged user namespaces (the Ubuntu 24.04 default), bwrap needs a profile [unverified];
  the install check reports this (10.5).
- Cost: about 75 ms from spawn to exit of an empty guest [measured: linux probe].

`RLIMIT_CPU` is not used: it counts CPU over the whole life of the process, and the guest lives as long as the
session. Time is bounded per turn by the wall clock (7.3).

### 5.3 macOS

The guest runs under `sandbox-exec -f <profile>` with the macOS probe's deny-default profile [measured: macos probe],
plus the project's read rule and scratch at its persistent path.

On macOS 15 and 26 the probe measured:

- denied: the network, reads outside the allowed paths (also through hard and symbolic links), writes outside
  scratch, every process spawn, fork, signals to the host, and the host name;
- boot works once dyld may read `/` and the metadata of the linked dylib paths.

Limits:

- `RLIMIT_AS` and `RLIMIT_DATA` cannot be set, and `RLIMIT_CPU` is not enforced [measured: macos probe].
- Memory is bounded by the host's `phys_footprint` watchdog, which overshot 512 MiB by 53-58 MiB. The memory limit
  is therefore set at least that much below what the machine can spare [inference].
- `sandbox-exec` is deprecated by Apple but works on macOS 15 and 26 [measured: macos probe]. CI runs the containment
  tests on every macOS release the plugin supports (D-0016). If it stops working, RAX fails closed.
- Cost: a sandboxed spawn takes 20.7 ms, a plain one 12.6 ms [measured: macos probe].

### 5.4 Failing closed

Before the first launch, and whenever a launch fails, the host checks what it needs:

- Linux: bwrap, systemd-run, the user instance, cgroup delegation, user namespaces;
- macOS: `sandbox-exec`.

The guest then sends a boot frame that reports its own containment:

- Linux: `Seccomp 2`, `NoNewPrivs 1`, `CapEff 0`, the cgroup;
- macOS: a denied probe write outside scratch.

If any check fails, the `ruby` tool returns an error that names what is missing and how to fix it. Containment cannot
be turned off: there is no unsandboxed fallback, no flag and no environment variable for it.

### 5.5 Path names the guest can see

The guest learns host path names:

- on Linux, `/proc/self/mountinfo` shows the bind sources and the user name, and, on hosts like the one measured,
  also the host name through the LVM device name [measured: linux probe];
- on macOS the paths themselves are real [measured: macos probe].

This is accepted. The only reader of the guest's output is the same Claude session, which already works with those
paths through Claude Code's own tools. The guest has no network to send them anywhere.

## 6. The driver and the wire

### 6.1 Boot

The host starts `ruby --disable-gems --disable=error_highlight -I<bundled gem libs> /rax/driver.rb <project>
<scratch>`, without a JIT (D-0015); the driver is `core/guest/driver.rb`, outside `core/lib`, which never evaluates
anything. error_highlight is off in the guest because the host draws the caret (7.5). The driver:

1. captures the methods it relies on as `UnboundMethod`s and calls them with `bind_call`: `IO#syswrite`,
   `IO#sysread`, `Marshal.dump`, `Marshal.load`, `JSON.generate`, `JSON.parse`, `Kernel#inspect`, `Module#name`,
   `Kernel#class`;
2. requires json, set, date, time, pp, stringio, strscan, digest and did_you_mean, loaded through the ISeq cache;
3. sets `Regexp.timeout`, installs the `Warning.warn` capture and the definition hooks (7.2), and defines `PROJECT`
   and `SCRATCH` as `Pathname`s;
4. ignores `SIGXFSZ`, so a write past `RLIMIT_FSIZE` fails with `EFBIG` instead of killing the guest [measured];
5. freezes its own module, so that the LLM's code cannot redefine it. A patch of the driver would be a definition
   statement (8.4), run again on every restore, and would break every later guest of the session [measured];
6. sends `boot` with the Ruby version, the containment self-report (5.4) and the boot time.

The `-I` list holds the bundled gems scripts commonly require: csv, bigdecimal, base64, rexml, matrix, prime,
ostruct, benchmark and logger. Fiddle is left out because it makes native calls. The ISeq cache lives under
`$RAX_HOME/iseq/<version>-<platform>`; the host builds it before its first guest (and `rax doctor` does), and the
guest can only read it. The host compiles each file under the path the guest sees (`/opt/ruby/...` on Linux), so
`__FILE__` and `require_relative` inside them stay right, and names each entry by that path, the file's size and
its mtime; the driver's `load_iseq` hook loads an entry only when all three match. It cut the guest's boot from
about 11.7 ms to 7.3 ms [measured: Linux, 3 boots each].

### 6.2 Frames

Each frame is one JSON object per line, at most 64 MiB; bytes (snapshots) are base64. The host writes to the guest on
fd 3, and the guest to the host on fd 4. Output of the LLM's code goes to fd 1 and 2, which the host drains
continuously.

| Frame | Direction | Fields |
|---|---|---|
| `boot` | guest -> host | `ruby`, `containment`, `boot_ms` |
| `run` | host -> guest | `turn`, `code`, `soft_ms`, `value_chars` |
| `result` | guest -> host | `turn`, `status` (`ok`, `error`, `timeout`), `value` (7.4), `error` (7.5), `changes` (7.2), `warnings`, `losses`, `snapshot` (bytes), `ms` (`ruby`, `snapshot`), `allocated` |
| `restore` | host -> guest | `definitions` (a list of `{turn, line, code}`), `snapshot` (bytes) |
| `restored` | guest -> host | `failed_definitions` (`{turn, line, error}`), `dropped` (names Marshal could not load) |

The driver is broken if the host gets a frame it cannot parse, an unknown frame, a frame over the cap, or a turn
number out of sequence. The host then kills the guest and restores (7.3).

### 6.3 Output attribution

The driver flushes `$stdout` and `$stderr` before it writes `result`. A write to a pipe completes into the pipe
buffer, so once the host has read `result`, it drains fd 1 and 2 without blocking up to the end of what is there.
That is the turn's output. Anything a thread of the LLM writes after its turn has ended is shown with the next turn,
as background output.

### 6.4 Room for capabilities later

The wire is synchronous request and reply, so a capability call from the guest to the host would be one more frame
pair. A pipe round trip measured 8.5 µs [measured: X13]. Any capability (an LLM call for sub-tasks, a web fetch)
brings back policy, approval and the journaling of effects, and needs its own decision.

## 7. A turn

### 7.1 Execution

The driver runs `TOPLEVEL_BINDING.eval(code, "turn-%04d.rb" % n, 1)` in its main thread. The turn's value is kept as
`_`; values of earlier turns are not kept (they would pin large values in memory). A turn that raises keeps every
change made before the exception (D-0017).

### 7.2 Changes

For each turn, the driver reports:

- **defined**: methods (owner, name, arity, `turn:line`), classes and modules. These come from the hooks:
  `method_added`, `singleton_method_added` and `const_added` on `Object`'s singleton class, and a module prepended to
  `Module` for definitions in modules [measured: X7; inference for modules]. They are cross-checked with
  before/after diffs of `Object`'s methods and the top-level constants.
- **assigned**: new or rebound locals, main's ivars and top-level value constants, each with its class and size
  (`Array, 120 items`, `String, 4.2 KB`).
- **removed**: names that disappeared.
- **losses**: names whose `Marshal.dump` failed, with the reason in Ruby's words (`can't dump hash with default
  proc`). Claude is told that these will not survive a restart (D-0017).

### 7.3 Budgets and kills

| Limit | Default | When it is reached |
|---|---|---|
| soft wall clock per turn | 60 s | the watchdog thread raises `Rax::TurnTimeout` in the main thread; the turn ends as `timeout`, and the session lives |
| hard wall clock per turn | soft + 10 s | the host kills the guest |
| guest memory | 2 GiB | Linux: OOM kill by the kernel; macOS: the watchdog kills |
| scratch | 1 GiB in all, 256 MiB per file | the host poll kills; `RLIMIT_FSIZE` gives `EFBIG` |
| open files / tasks | 256 / 256 | `EMFILE` / `EAGAIN` in the guest |
| output kept per turn | 16 MiB | the rest is counted and discarded |
| snapshot | 512 MiB | names past the cap are reported as losses |

- The defaults are first values. C9 tunes them, and the person can set them in `$RAX_HOME/config.json`.
- Claude may lower the soft budget for a call (`timeout_s`), but never raise it past the configured maximum.
- A kill ends the turn as `killed`. Its causes are the hard clock, memory, scratch, a broken frame, or the guest's
  death. The turn's changes are lost, the next guest is restored to the end of the previous turn (8.5), and the
  observation says which limit was hit and that the turn's changes are gone.
- The soft clock lands late inside long C calls: 100-300 ms after the deadline was measured [measured: E23]. The hard
  clock covers the rest.

### 7.4 The observation

The observation is plain, short text in a fixed order. Empty sections are left out:

```
turn 12 ok in 38 ms
=> {"lib/a.rb"=>3, "lib/b.rb"=>11, ...} (Hash, 214 entries; 9.1 KB, first 2000 chars shown)
stdout (3 lines):
scanned 214 files
defined: TodoScan.parse/1 (turn-0012.rb:3), class TodoScan
assigned: todos (Hash, 214 entries)
not kept across restarts: index (Hash with default proc)
warnings: turn-0012.rb:7: warning: ...
```

- **The value** is rendered in the guest by `PP.singleline_pp` into a buffer that stops at the limit (2,000
  characters by default), so a huge value is never fully rendered. Its class and size come with it.
- **The output** is cut to its first and last lines within a limit (8,000 characters by default), with counts of
  what was left out. The whole output stays in a blob, and Claude can read anything again from Ruby.
- **Every string from the guest** is shown as data: invalid UTF-8 is replaced, and control characters other than
  newline and tab are escaped.

### 7.5 Errors

```
turn 13 error in 2 ms
NoMethodError: undefined method 'lenght' for an instance of String
turn-0013.rb:3
    total = name.lenght
                ^^^^^^^
Did you mean?  length
```

The driver sends:

- the error class;
- `detailed_message(highlight: false)`, which includes did_you_mean's suggestions;
- the backtrace frames that belong to turns (`turn-NNNN.rb:line:in 'label'`), plus the first frame outside them;
- the node id of the innermost turn frame.

The host finds that node in its Prism parse of the turn's journaled source and calls `ErrorHighlight.spot` on it for
the caret line [measured: X1]. Syntax errors never reach the guest: the host returns Prism's diagnostics with the
line and a caret (3.3).

## 8. Persistence and restore

### 8.1 Store

```
$RAX_HOME/                                  # default $XDG_DATA_HOME/rax or ~/.local/share/rax
  config.json                               # the person's limits (7.3)
  iseq/                                     # ISeq cache, written at install
  projects/<name>-<hash>/                   # <hash>: first 16 hex digits of SHA-256 of the project's real path
    project.json                            # the project's real path
    lock                                    # flock, held by the MCP server that owns the guest
    journal.jsonl                           # the record of every turn
    blobs/<sha256>                          # code, output, values, errors, changes
    snapshots/<turn>.bin                    # the last three, written by the host from the guest's bytes
    index.json                              # the summary the SessionStart hook prints
    scratch/                                # the guest's only writable directory
  archive/<name>-<hash>-<time>/             # sessions reset by ruby_reset
```

Files are created 0600 and directories 0700. Blobs, snapshots and the index are written atomically (temp file,
fsync, rename, directory fsync).

### 8.2 Journal

The journal keeps the current code's record format. Each record is one CanonicalJSON line with `v`, `n` (gapless),
`t`, `at` and `sum` = `"sha256:" + hex(SHA-256(the record without sum))`. A torn last line is cut, and the cut is
recorded.

| `t` | Fields |
|---|---|
| `session_open` | `project`, `ruby`, `platform`, `rax_version` |
| `guest_start` | `reason` (`new`, `restore`, `kill`), `boot_ms`, `restore_ms`, `failed_definitions`, `dropped` |
| `turn_begin` | `turn`, `code_ref` |
| `turn_end` | `turn`, `status` (`ok`, `error`, `timeout`), `code_ref`, `value_ref`, `output_ref`, `error_ref`, `changes_ref`, `definitions` (`line`, `last_line` and the byte offsets `from`, `to` of each statement, 8.4), `snapshot` (turn number or null), `locals` (the session's locals, the scope the next turn is parsed in), `losses`, `ms`, `allocated` |
| `turn_killed` | `turn`, `limit`, `output_ref` |
| `session_reset` | `archive` |

The journal is the audit record of what Claude ran, what it saw, and what was kept. It is not replayed (D-0017).

### 8.3 Snapshots

After every turn that was not killed:

1. The driver dumps, name by name with `Marshal.dump`, the locals of `TOPLEVEL_BINDING`, main's ivars, and the
   top-level constants that are not classes or modules. Names Marshal refuses become losses (7.2).
2. The driver sends the bytes to the host.
3. The host writes them to `snapshots/<turn>.bin` without reading them, and keeps the last three.

Only a later guest ever loads a snapshot; the host never calls `Marshal.load` on guest data [docs:
https://docs.ruby-lang.org/en/4.0/Marshal.html]. Dumping a 630 KB session took 7.8 ms [measured: X5]. When the dump
time passes 100 ms, it is shown in the observation's footer.

### 8.4 Definition statements

When a turn ends with any status but `killed`, the host takes the top-level statements of its Prism tree and keeps
those that define code:

- `def`, `class`, `module`, `class << self`, `alias`, and constant writes;
- calls of `require`, `require_relative`, `load`, `include`, `extend`, `prepend`, `using`, `private`, `public`,
  `module_function`, `attr_*`, `define_method`, `Struct.new` and `Data.define`;
- any other statement whose line range holds a definition the driver reported (a `define_method` inside a loop, an
  `eval` that defines).

Their line ranges are journaled in `turn_end`. A statement after the point where the turn raised is not kept, because
it never ran.

### 8.5 Restore

A guest is restored in three cases: when the MCP server starts (in the background, so the first call seldom waits),
after a kill, and when the standalone loop opens the project.

1. The host boots the guest (5, 6.1).
2. The host sends `restore` with every definition statement of every finished turn, in turn order, each with its turn
   and line, so that `source_location` and backtraces stay right. The driver runs each one with output discarded. A
   statement that raises is retried once after step 3, because it may need a value. If it still raises, it is
   reported, not fatal.
3. The driver loads the latest snapshot name by name. A name that fails to load (because its class is gone) is
   reported.
4. The host journals `guest_start`. The next observation starts with a line that says what was restored and what was
   not:

```
restored session: 41 turns, 12 definitions, 9 values (412 ms)
not restored: index (not dumpable), scan_helper (turn-0030.rb:4: NameError: uninitialized constant Foo)
```

Restore runs definition statements again, and they read the project as it is now: a class body that reads a file gets
today's contents. This is accepted with D-0017. Values come from the snapshot and are not recomputed.

### 8.6 Two Claude Code sessions in one project

The MCP server that holds `lock` owns the session. A second server in the same project restores a guest from the same
store into an **ephemeral** session. It works, but writes nothing to the store, and the first line of every
observation says that its changes will not be kept. Once the first server has exited, a server that starts next takes
the lock.

### 8.7 Reset

`ruby_reset` (10.2) kills the guest, moves the project's directory to `archive/` (scratch included), and starts an
empty session. `rax reset` does the same from a terminal. Nothing is deleted; the person removes archives.

## 9. Determinism

There is no replay, so there are no pins: `Time`, `Random`, `SecureRandom` and the clock behave as in any Ruby
(D-0017). The host keeps nothing that depends on the guest's object ids, hash seeds or addresses.

## 10. The Claude Code plugin

### 10.1 Layout

The repository is its own plugin marketplace, and the plugin is the repository root (`"source": "./"`): Claude
Code copies only the plugin's directory into its cache, so `bin/rax` could not reach `core/` from a subdirectory
[docs: https://code.claude.com/docs/en/plugins/loading.md].

```
.claude-plugin/marketplace.json     # the marketplace "rax", listing the plugin at ./
.claude-plugin/plugin.json          # the plugin, with its MCP server "rax": ${CLAUDE_PLUGIN_ROOT}/bin/rax mcp
hooks/hooks.json                    # SessionStart: ${CLAUDE_PLUGIN_ROOT}/bin/rax hook session-start
skills/ruby-workspace/SKILL.md
bin/rax                             # finds Ruby 4.0.10, runs core/lib/rax/cli.rb
```

The MCP server is declared in `plugin.json`, not in a root `.mcp.json`, which Claude Code would also read as the
project's own MCP configuration when it runs in this repository. The server finds the project through
`CLAUDE_PROJECT_DIR`, which Claude Code sets for it.

### 10.2 Tools

| Tool | Input | Does |
|---|---|---|
| `ruby` | `code` (string); `timeout_s` (optional integer, at most the configured maximum) | runs one turn (3.3) and returns the observation as text; `isError` is set when the turn raised, timed out or was killed |
| `ruby_reset` | `confirm: true` | resets the session (8.7) |

The tool descriptions are short, because they are paid for in every session. They say:

- what the session is, and that it persists per project;
- that the project is read-only and `SCRATCH` is writable;
- that there is no network;
- which libraries are preloaded.

Permissions: the person allows `ruby` once, so Claude uses it without prompts; `ruby_reset` keeps asking. The rule
is `mcp__plugin_rax_rax__ruby`, granted with `/permissions`. A plugin cannot ship permission rules for its own tools
[docs: https://code.claude.com/docs/en/plugins/security.md], so the README tells the person how.

### 10.3 The SessionStart hook

`rax hook session-start` reads only the current project's `index.json`. It starts no guest; the cost is about 50 ms of
Ruby boot. It prints at most 40 lines:

- the number of turns so far;
- the names in the session, with kind and size;
- the methods and classes, with their turns;
- the losses;
- one line on using the `ruby` tool.

It prints nothing for a project without a session. It never fails the Claude Code session: on any error it prints
nothing and logs the error to `$RAX_HOME/hook.log`.

### 10.4 The skill

The `ruby-workspace` skill tells Claude when the Ruby session pays off, and how to use it:

- keep plans, findings, checklists and intermediate results as Ruby values (`Data` classes, arrays, hashes) and small
  methods, instead of writing Markdown notes;
- read and aggregate many files or large outputs in Ruby, and bring back only the summary;
- define helpers once and reuse them across turns and sessions;
- keep values dumpable: no default-proc hashes for state worth keeping (`Hash.new(0)` is fine);
- write files for the person with Claude Code's editing tools, not from Ruby.

### 10.5 Install

1. Add the marketplace and install the plugin: `/plugin marketplace add ryosk7/RAX`, then `/plugin install rax@rax`.
2. Ruby 4.0.10 must be installed. `bin/rax` looks for it in `RAX_RUBY`, then on `PATH`, then in rv's and rbenv's
   default locations, and reports what it found and what it needs.
3. `rax doctor` checks the containment requirements (5.4), builds the ISeq cache, runs a contained test turn, and
   prints what to fix. The MCP server runs the same checks before its first guest.

### 10.6 Other agent CLIs

Codex CLI and Antigravity CLI can use the same MCP server. Each needs its own packaging (its configuration, its way to
inject the session summary, its instructions file) and a check of its MCP support [unverified]. They come after C9.

## 11. Security

| # | Threat | Mitigation | Residual risk |
|---|---|---|---|
| T1 | The LLM's Ruby reads or changes something outside the project and scratch, reaches the network, or starts a process | containment (5) and failing closed (5.4), tested on both platforms by the containment suite (13) | a kernel or sandbox bug; on Linux the seccomp list is a denylist; macOS has no syscall filter |
| T2 | Prompt injection in project files steers Claude's Ruby | the guest cannot write the project, reach the network or start processes; at worst it wastes its budgets or its own state | Claude's own tools stay under Claude Code's permissions, which RAX does not change |
| T3 | Ruby reads secrets inside the project (`.env`) | the guest's output goes only to Claude, which can read those files with its own tools anyway; there is no network | the same as with Claude Code's Read tool |
| T4 | Runaway code | 7.3: soft and hard clocks, memory, scratch, files, tasks; kill and restore | the macOS memory watchdog overshoots by about 55 MiB |
| T5 | The guest attacks the host through its output | JSON frames with size caps; no `eval`, `Marshal.load`, `send` or constant lookup of guest data in the host; paths in frames are never opened; observation text is escaped (7.4) | a bug in the host's JSON parser |
| T6 | LLM code crafts a snapshot | only a later guest loads it, with the same rights as the code that wrote it | none beyond T1 |
| T7 | LLM code plants links in scratch | the host never follows links under scratch: the quota is an `lstat` walk, reset renames the directory, and the host neither executes nor loads anything in scratch | - |
| T8 | The LLM patches the driver | captured methods (6.1); a broken protocol kills and restores (6.2); diffs check the hooks (7.2) | a patched driver can lie about its own session's value, changes and losses, which misleads only the same Claude |
| T9 | Two sessions write the same store | `flock`; the second session is ephemeral (8.6) | - |
| T10 | The guest sees host path names | accepted (5.5) | - |

Ruby stays pinned to 4.0.10 (D-0008); the guest is updated together with the host.

## 12. Performance

These are the measured costs a call can pay:

- sandbox launch: 75 ms on Linux, 21 ms on macOS, once per server start and off the critical path (8.5);
- restore: re-running 1,000 definition-heavy turns took 13 ms, and a 630 KB snapshot loads in 13-14 ms
  [measured: X5];
- a Prism parse: 0.13 ms [measured: X7];
- a turn's own overhead: hundredths of a millisecond [measured: E7].

The cost that matters is the observation's tokens, which section 7.4 keeps small and C9 measures. S9 showed what
happens otherwise: on one task, observations that carried the data cost more than twice the tokens of JSON tool
calling [measured: E30]. Every observation records the Ruby time (D-0015). If Ruby time ever becomes a large share
of a turn, a JIT is reconsidered.

## 13. Testing and verification

- `make verify` stays the one entrypoint: the Ruby pin, then every minitest file with warnings on. Tests never call
  an LLM or the network, and never touch the person's real store: they use a temporary `$RAX_HOME`.
- **Containment suite**: the probes of `experiments/linux` and `experiments/macos` become tests that launch real
  guests through the production launcher. They cover the denials (network, reads and writes outside, links, spawn,
  fork), the limits (memory, clocks, scratch, files), the fail-closed cases and the guest's self-report. On Linux
  they run in `make verify`. On macOS they run in the GitHub Actions workflow on `macos-15` and `macos-26` (D-0016),
  which runs the whole suite.
- **Driver and wire**: frames, output attribution, broken frames, a driver patched by LLM code, and kills at each
  limit.
- **Observation goldens**: values, truncation, changes, losses, errors with carets, syntax errors, restore lines.
- **Persistence**: restore after a kill and after a server restart, with:
  - definitions of every kind in 8.4;
  - values of every kind in X2;
  - failing definitions, a missing snapshot, a torn journal line;
  - the lock and an ephemeral session;
  - reset.
- **MCP**: a scripted client over stdio (initialize, tools/list, tools/call, errors) against the real server.
- **Plugin**: the hook's output from fixture indexes; `rax doctor` with missing requirements.
- The English-only test stays.

## 14. What happens to the current code

| Code | Fate |
|---|---|
| `canonical_json`, `blob_store`, `journal` (record format, checksums, torn-tail cut) | kept; the journal loses the anchor and the keyed values |
| `model/openai_compatible`, `http_transport`, `sse`, `model` | kept for the standalone loop |
| `terminal` (sanitizing) | kept for the CLI |
| `loop`, `observation`, `cli` | rewritten for the guest |
| `script/*`, `script`, `value`, `effects/*`, `effects`, `effect_request`, `policy`, `vault`, `keyed`, `session_keys`, `session`, `recovery`, `audit` and their tests | deleted; they built the interpreter and its effect handler (D-0011) |
| `experiments/s9` | kept as the record of the subset's measurement; C8 reuses its tasks |
| `experiments/linux`, `experiments/macos` | kept as records; the tests of 13 replace them as checks |

## 15. Alternatives considered

- **A subset interpreter in the host** (the previous design): rejected by D-0011. Without CRuby it is not Ruby.
- **The guest in the host's VM** (`Ruby::Box`, Ractor): gives no isolation [measured: E8, E24].
- **Full replay for restore**: gives exact values, but its cost grows with all past compute and its results drift
  when files change. Rejected by D-0017.
- **Fork per turn for rollback**: cheap (1-17 ms [measured: X6]), but D-0017 keeps failed turns' changes, and the
  guest's containment denies fork on both platforms.
- **A container or VM per guest** (Docker, Lima, Apple's Virtualization framework): stronger isolation, but it takes
  seconds to start, needs a daemon installed, and needs a filesystem bridge for the project. The process sandboxes
  meet G2 in tens of milliseconds [inference].
- **ruby.wasm**: under Node, `system` silently succeeded without running anything and memory was unbounded; under
  wasmtime, the Ruby binding lagged behind critical security fixes [measured: E21]. It would still need a process
  sandbox around it.
- **Every file read through a capability**: rejected by D-0017. Ruby's own file API is the point.

## 16. Plan

The roadmap is `docs/roadmaps/core.md`. Each step ends with `make verify` green and, from C3 on, the macOS workflow
green.

### C1: Retire the interpreter

Delete the code listed in section 14 and its tests, keep and adapt the rest, and rewrite `AGENTS.md` for this design.
Accepted when `make verify` passes with only the kept code, and no reference to the deleted modules remains.

### C2: Linux guest launcher

`Rax::Guest::Linux`: the launch of 5.2 with the project and scratch binds, the cgroup watchdog, failing closed (5.4)
and the guest's self-report. Accepted when the containment suite passes on Linux and no fail-closed case starts a
guest.

### C3: macOS guest launcher

`Rax::Guest::Macos`: the profile of 5.3, the memory, wall-clock and scratch watchdogs, and process-group cleanup.
Accepted when the containment suite passes on `macos-15` and `macos-26` in GitHub Actions.

### C4: Driver, wire and turns

The driver (6.1), the frames (6.2), output attribution (6.3), and the soft and hard budgets with their kills (7.3).
Accepted when a host can run turns whose locals, methods and classes persist, every limit ends a turn as specified,
and a broken or patched driver leads to a kill.

### C5: Observations

The Prism syntax check, changes and losses (7.2), value rendering and truncation (7.4), and errors with carets (7.5),
with golden tests.

### C6: Persistence

The store (8.1), the journal (8.2), snapshots (8.3), definition statements (8.4), restore (8.5), the lock and
ephemeral sessions (8.6), reset (8.7), and the index. Accepted when the persistence tests of section 13 pass on both
platforms.

### C7: MCP server and plugin

`rax mcp` (stdio JSON-RPC, at the MCP revision Claude Code negotiates, checked against the specification), the tools
(10.2), the hook (10.3), the skill (10.4), the marketplace and `rax doctor` (10.5). Accepted when the scripted MCP
client passes, and the person has installed the plugin and used it in a real Claude Code session. The person
accepted instead a real `claude -p --plugin-dir` session that called the ruby tool and answered right (2026-12-19,
D-0020).

### C8: The standalone loop on CRuby

`rax run` drives a local model through an OpenAI-compatible server. The model's ```ruby blocks become turns of the same
session machinery. S9's tasks run again on CRuby, against JSON tool calling: the local half of G5.

Result (`experiments/c8/results.md`): RAX succeeded on 11 of 12 tasks against 10, with 23,725 tokens against 51,393
(53.8% fewer) and 37 model calls against 43 [measured: C8, one run per arm on the local 27B model].

### C9: The measurement in Claude Code

A task set runs through `claude -p`, with and without the plugin: S9's tasks adapted, plus tasks that read and
aggregate a repository. Tokens and success come from its JSON output. This spends the person's Claude usage, so the
task set, the number of runs and the cost estimate are shown to the person first, and it runs only after their OK.

Result (`experiments/c9/results.md`): 33/33 successes in both arms and 6.0% more tokens with the plugin, but Claude
never called the ruby tool in the 22 counted runs, so G5 is neither shown nor refuted in Claude Code. What makes
Claude choose the tool (10.1-10.4) is sent back first [measured: C9, Opus 5.5, 66 runs].

After D-0022 the plugin marks the ruby tool `anthropic/alwaysLoad` (Claude Code then shows it without a tool
search) and gives server instructions on when to use it. Claude then used it in 22 of 33 runs (39 ruby turns), at
33/33 successes, but with 12.1% more tokens and 12.8% more reported cost than the plain arm: on tasks of 2 to 5
turns, a ruby turn replaces a Read or a Grep of similar size, and Claude Code's own context, read again each turn,
is most of the tokens [measured: C9 after D-0022, Opus 5.5, 33 runs]. As a plugin inside Claude Code, RAX does not
save tokens on these tasks; G5 holds with Ruby as the harness (C10). Larger tasks were not measured.

### C10: Ruby as the harness, with Claude as the model

`Rax::Model::ClaudeCode` runs one long-lived `claude -p` with `--tools ""`, RAX's own `--system-prompt`, no MCP
servers and no settings, in an empty directory, over stream-json; each call sends only the messages that are new
since the last reply, and a request that does not continue the conversation is refused. `rax run --claude MODEL` uses
it. C9's tasks run through it and are compared with C9's plain runs (`experiments/c10/PROTOCOL.md`). Checked before
the run: the process reports no tools and no MCP servers, and its fixed prompt overhead was about 600 tokens against
about 35,000 for Claude Code [measured: C10 V1]; a three-call conversation stayed in one process with cache reads
[measured: C10 V2].

Result (`experiments/c10/results.md`): 33/33 against Claude Code alone's 33/33, with 92.7% fewer tokens (152,863
against 2,096,647) and 74.6% lower reported cost [measured: C10 run 2, Opus 5.5, 33 runs each]. Run 1 found a defect
(reply frames over 64 KB were cut on a non-blocking pipe), fixed before run 2.

The guest cannot write the project outside `.rax` (D-0017), so in C10 the task's files lived in SCRATCH.

### C11: Knowledge as Ruby in `.rax`

What agents keep as Markdown notes, RAX keeps as Ruby in the project (D-0021): the guest can write the project's
`.rax` and nothing else in it, and every new guest loads `.rax/*.rb` in name order (`Kernel#load`, under the soft
clock) before the session is restored, so the session's own later definitions win. A file that raises is reported
("not loaded: .rax/b.rb:2: ...") and the rest still load; a load the guest does not survive is reported and the
session goes on in a new guest without them. The boot self-report must show `.rax` writable; its bytes count
towards the scratch quota. The loop's prompt, the ruby tool's description, the skill and the SessionStart summary
name `.rax`. The hidden session store stays: `.rax` is the layer the person can read, edit and commit.

Checked with Claude (Opus 5.5, `rax run --claude`, 2026-12-19): a first session asked to keep a monthly helper wrote
`.rax/sales_totals.rb` (a `SalesTotals` module); a second session with an empty session store reported "loaded
.rax: sales_totals.rb" and answered right, but recomputed instead of calling the helper, because nothing told it
what `.rax` held before its first block. `rax run` now opens the task with the list of `.rax/*.rb` and each file's
first comment line (`core/lib/rax/knowledge.rb`). Checked again the same way: the model's first block called
`SalesTotals.by_item("sales-12.csv")` and answered right in 2 model calls and 2,276 tokens, against 3 calls and
4,225 tokens before the change [measured: C11, Opus 5.5, one run each; 0.075 USD reported for all three runs].

## 17. Later

- Capabilities from the guest to the host (6.4), with policy, approvals and the journaling of effects. The first
  candidates are a sub-LLM call for map-reduce over data (the recursive-LM pattern) and a web fetch. Each needs a
  decision.
- Packaging for Codex CLI and Antigravity CLI (10.6).
- A seccomp allowlist on Linux, if the guest's syscall surface can be traced in CI (5.2).
- A JIT, if the recorded Ruby time calls for it (D-0015).
- `Ruby::Box`, once it leaves experimental status and Marshal works with it.
