# rws (Ruby Workspace): design

rws gives coding agents a real CRuby to think in. An agent (Claude Code, Codex, any agent with a shell) runs
`rws ruby -e 'CODE'`, and the code runs in a persistent session of CRuby (ruby master, D-0030) that belongs to the
project. Locals,
methods, classes, constants and procs stay for the next call, for the next agent session, and for every agent working
in the same project. In one call the agent's Ruby searches, reads, decides, edits and checks, and only what it prints
comes back into the agent's context. The code runs in a restricted `Ruby::Box` whose gates are in CRuby itself, on a
CRuby built with rws's patches (`box/`): it reads and edits the project except `.git/`, has no network, starts no
process, and every write is journaled so a call's edits can be undone.

This document describes what is built. Why it is built this way, the patches to CRuby and their order are in
`rax-next.md`; the patches and their escape suite are in `box/README.md`; the drafts for ruby-core are in
`ruby-core-proposals.md`. It replaces the earlier design of a separate guest process under an OS sandbox (D-0010 to
D-0021), which git history keeps.

## 0. Decisions and evidence

### 0.1 Binding decisions (`.rws/decisions.rb` is authoritative)

| Decision | What it fixes here |
|---|---|
| D-0007 | No LLM provider API keys. |
| D-0011 | The LLM's Ruby is run by CRuby itself: the full language and standard library, never an interpreted subset. |
| D-0012, D-0016 | macOS is supported and verified on macOS (GitHub Actions `macos-15` and `macos-26`), not inferred from Linux. |
| D-0015 | No JIT where LLM code runs. The time spent running Ruby is recorded every turn. |
| D-0021 | The LLM's knowledge lives in the project as Ruby: `.rws/*.rb`, loaded in name order at every session start. |
| D-0023 | rws works inside the agents people already use, as a Ruby code mode whose state persists. |
| D-0024 | The LLM's Ruby may edit project files (journaled, undoable); the old `rax run` and its model clients are removed. |
| D-0025 | `Ruby::Box`, patched where needed, is the only boundary; no OS layer under it. |
| D-0026 | One host process per project owns the session; every entry reaches it; the common entry is the shell command `rws ruby`. |
| D-0027 | No MCP server and no plugins: `rws ruby` is the only entry, and `rws setup <agent>` installs everything. |
| D-0029 | rws is built as a feature of Ruby, in three layers: CRuby patches, a bundled gem (D-0031), and what agents need outside it. |
| D-0030 | The CRuby patches are made on ruby master; Ruby is pinned to master's version (`.ruby-version`, 4.1.0). It replaces D-0008's pin to 4.0.10. |
| D-0033 | Everything is named rws; layer 3 is the extension of the `rws` command (agents/lib/rws/extension.rb). |

Still in force from earlier decisions: one user, no multi-tenancy (D-0009); value is measured by cost in tokens
first, then success rate (D-0009); a failed turn keeps its changes (D-0017).

### 0.2 Evidence legend

- [measured: En] an entry in `docs/design/evidence.md`; [measured: Xn] an experiment in
  `docs/research/cruby-harness-features.md` (Ruby 4.0.10, Linux).
- [measured: G5'] `experiments/g5p/results.md`; [measured: escape suite] `make box-escapes`.
- [docs: ...] a primary source. [inference] a design judgement not yet turned into a test or a measurement.

## 1. Scope

### 1.1 How it is used

1. The person builds the box Ruby once (`box/build-ruby`), puts `bin/` on PATH and runs `rws setup claude` or
   `rws setup codex` (section 10). Nothing else changes in how they use their agent.
2. When an agent session starts in a project, the SessionStart hook tells the agent in a few lines what the project's
   Ruby session already holds, which notes it kept and which `.rws/` files it loads.
3. The agent runs `rws ruby -e 'CODE'` from its shell. rws runs the code in the project's session and prints a compact
   observation: the files the call wrote, the value, the output, the error with its location, what the call defined,
   and which values will not be kept.
4. Everything stays for the next call and the next agent session. `rws undo` puts the latest call's writes back.

### 1.2 Goals

| # | Goal | Checked by |
|---|---|---|
| G1 | An agent runs CRuby through one shell command, in a persistent per-project session shared by every agent in the project, with one setup command per agent. | `test/core/host_test.rb`, `test/agents/codex_shell_test.rb`, `setup_test.rb` |
| G2 | The LLM's code reads and edits the project except `.git/`, reaches no network, starts no process, loads Ruby only from the standard library, the installed gems and the project, and is bounded in CPU time and allocation, on Linux and macOS. When the box cannot be made, nothing runs. | the escape suite, `test/containment`, the fuzz test |
| G3 | The session survives the box, the host and the agent: definitions, values and procs, by the box image. Every loss is reported, never silent. | `test/agents/session_test.rb`, CRuby's `test_box` |
| G4 | Every call returns a compact observation: data stays in Ruby, and only what the agent asks for reaches its context. | the observation goldens |
| G5' | **The central claim, measured:** multi-step tasks in Claude Code and in Codex succeed at least as often with fewer tokens with rws than without it. | `experiments/g5p` |

G5' holds on the measured tasks: Codex 18/18 in both arms with 12.0% fewer tokens, Claude Code (Opus 5.5) 18/18 in
both arms with 32.4% fewer tokens and 33.3% less reported cost [measured: G5'].

### 1.3 Non-goals

- Network access and starting processes from the LLM's Ruby. The agent's own tools do those, under its permissions.
- Writing `.git/` from the LLM's Ruby: git history is the person's record.
- Capabilities that let the box call back into the host (an LLM call, a web fetch); each needs its own decision.
- A second wall under the box (D-0025). Section 11 says what that costs.
- A JIT where LLM code runs (D-0015). Windows. Several users.

## 2. Glossary

- **Host**: the trusted Ruby process `rws host PROJECT`, one per project. It owns the session store and the box, and
  serves the entries over a Unix socket.
- **Entry**: a client of the host: `rws ruby`, `rws undo`, `rws reset`. An entry starts the host when none is
  listening.
- **Box**: the restricted `Ruby::Box` in the host's process that runs the LLM's code (section 5).
- **Driver**: the small Ruby program evaluated in the box first; it runs turns and answers the host in JSON strings.
- **Turn**: one call of `rws ruby`: one piece of Ruby code run against the session.
- **Session**: the box's live state (top-level locals, main's ivars, the methods, classes, modules, constants and
  procs the session's code made) plus its record on disk. One per project.
- **Project**: the git top level of the directory the entry runs in, or that directory when it is not in git.
- **Image**: the box image of the session after a turn (`Ruby::Box::Image`), from which a new box is restored.
- **Result**: what the host returns for one turn (`RWS::Result`): status, value, output, error, changes, timings.
- **Observation**: the text `rws ruby` prints for one turn to a model, made from the Result by the agents' extension.

## 3. Architecture

### 3.1 Components

```
agent's shell ── rws ruby -e CODE ──┐   (runs outside the agent's sandbox: a rule or setting from rws setup)
               rws undo / reset ────┤
agent's SessionStart hook ─> rws hook session-start (reads index.json and .rws/)
                                    │ Unix socket /tmp/rws-<uid>/<hash>.sock (directory 0700, owned by the user)
                                    v
host: rws host PROJECT (CRuby built from rws-master, RUBY_BOX=1, trusted, the person's rights)
  │ Prism: syntax check, error carets          session store: journal, blobs, images, edits, index, lock
  │ hard wall clock: Ruby::Box#stop            exits after 30 minutes without a request
  │
  │ Ruby::Box.new(project:, cpu_seconds:, memory_bytes:, journal:)   JSON strings in and out of Box#eval
  v
restricted box (same process; gates in C: files beneath the project, .git/ read-only, no network, no processes,
                .so only from an allowlist, no reach into other boxes or threads, CPU and allocation budgets)
  driver: turns, soft clock, definition hooks, ObjectSpace.watch_writes, Ruby::Box::Image dump and load
  TOPLEVEL_BINDING of the box: the LLM's locals, methods, classes, constants, procs
```

The code is in two layers (D-0029, D-0033). Layer 2, core/ (`RWS`, `core/lib/rws/`, the command `core/exe/rws`), is
the session: host, store, guest, driver and the commands `ruby`, `undo`, `reset`, `stop`, `doctor`, `host` and
`version`; its `rws ruby` prints the output and `=> value`, or the error, as Ruby would. Layer 3, agents/
(`RWS::Agent`), is what agents need: `rws setup`, the hooks and the observation. The command loads it from any
`rws/extension.rb` on the load path or in an installed gem (`RWS::CLI.add_command`, `CLI.printer`); bin/rws puts
both on the load path.

### 3.2 Trust boundaries

| Boundary | Trusted side | Untrusted side | What crosses |
|---|---|---|---|
| B1 the box | the host | the LLM's code, everything it computes, the driver once LLM code has run, images | code and limits in; JSON strings and output bytes out, each size-capped |
| B2 the project | - | file contents (may carry prompt injection) | read and written by the box, journaled |
| B3 the agent | the agent's permission system and the person | the agent's commands | `rws ruby` code in; observations out |
| B4 the socket | the user's own processes | - | requests and replies; the directory is the user's alone, so another user cannot connect |

The box is untrusted as a whole: the driver's own module is frozen at boot, but once the LLM's code has run it can
patch the core classes and libraries the driver uses. The host never evaluates,
`Marshal.load`s or `send`s anything the box produced. It parses JSON replies with size caps and treats every field as
data (section 11). An image is loaded only into a new restricted box.

### 3.3 One call

1. `rws ruby` reads the code (`-e`, or stdin), connects to the project's host (starting it if needed) and sends `run`.
2. The host parses the code with Prism. A syntax error returns Prism's diagnostics; the box is not touched and no turn
   is recorded as run.
3. The host makes sure the box is running and restored (8.4), journals `turn_begin` with the code blob, and evaluates
   `RWS::Driver.handle(<run frame>)` in the box under the hard wall clock.
4. The driver evaluates the code in the box's `TOPLEVEL_BINDING` as `turn-NNNN.rb`, line 1, under the soft clock,
   with the definition hooks on and `ObjectSpace.watch_writes` around it. It then renders the value, collects the
   changes, dumps the image and replies.
5. The host takes the box's output, reads the box's write journal for the turn (8.3), stores the value, output, error,
   changes and image, journals `turn_end`, rewrites the index and returns the Result, which the agents' extension prints as the observation (7.4).
6. If a budget or the hard clock ends the turn instead (7.3), the box is stopped, the host journals `turn_killed`,
   restores a new box from the previous turn's image, and says so in the Result.

## 4. CRuby features and the harness functions they serve

Each harness function is done by CRuby's own machinery where possible.

| Harness function | CRuby feature | How | Evidence |
|---|---|---|---|
| Containment | restricted `Ruby::Box` (B1, B2, B4) | authority by stack inspection; gates at the system call points in C | escape suite, fuzz test |
| Budgets and kills | B5: CPU at the timer interrupt, allocation in `newobj_of` and malloc, `Ruby::Box#stop` | the stop unwinds to the box's entry without the box's `rescue` or `ensure` | escape suite |
| Persistent state | the box's `TOPLEVEL_BINDING`, `Binding#eval(code, "turn-NNNN.rb", 1)` | a top-level `def` is a private method of `Object`; classes are top-level constants | X4, E4 |
| Values and code across restarts | `Ruby::Box::Image` (B7) | one dump of what the session made, procs and methods as source in their nesting; nothing is run again | image tests |
| What a call changed | `method_added`, `singleton_method_added`, `const_added`; `ObjectSpace.watch_writes` (B8) | definitions from the hooks; values whose objects were written from the write barrier | X7 |
| Project edits and undo | the box's write journal (`journal:`) | each project path journaled before its first write in a turn | `test/agents/session_test.rb` |
| Syntax check, carets | Prism and `ErrorHighlight.spot` in the host | 0.13 ms parse; the caret drawn on the journaled source | X7, X1 |
| Errors the LLM can fix | `detailed_message`, `did_you_mean`, `node_id_for_backtrace_location` | the driver sends the node id; the host draws the caret | X1, E25 |
| Soft time budget | a watchdog `Thread` calling `Thread#raise`; `Thread.handle_interrupt` around the driver's critical sections | the turn ends with `RWS::TurnTimeout` and the session lives | E20, E23 |
| A driver robust to monkey patches | `UnboundMethod#bind_call` on methods captured at boot | the driver's I/O, dumping and rendering ignore the LLM's patches | [inference] |
| Concurrency for the LLM | `Thread`, `Fiber`, `Ractor`, `TracePoint`, nested boxes | allowed in the box and confined to it (B2) | escape suite |

Not used: a JIT (D-0015); `fork` per turn; pins of `Time` and `Random` (there is no replay); `ObjectSpace.dump_all`
and CRIU (not restorable, not on macOS).

## 5. The box

The box is a `Ruby::Box.new(project:, cpu_seconds:, memory_bytes:, journal:)` in the host's process. What each patch
does is in `rax-next.md` section 5.2 and `box/README.md`; what the box guarantees:

| Property | In the box |
|---|---|
| Files | opened by walking from the project's directory descriptor, one component at a time with `O_NOFOLLOW`; a link is followed only when its target stays beneath the project. Writes to anything under `.git/` are refused wherever the path leads, also through links and hard links. Reads also below the standard library's roots and the installed gems (`Gem.path`). |
| File mutators | rename, unlink, mkdir, chmod, utime, link, symlink, truncate: gated the same way; a hard link's source counts as a write. |
| Processes | `exec`, `spawn`, `system`, backticks, `fork`, `Process.kill`, `trap`, `exit!`, `at_exit`, `Process.setrlimit`: refused. |
| Network | socket creation and name lookup: refused. |
| Code | `require` of Ruby from the standard library, the installed gems and the project; `.so` only from an allowlist (the standard library's own, bigdecimal, nkf, prism, racc); no Fiddle, no `load_from_binary`; no JIT. |
| Reach | no `Ruby::Box.root`, `main` or other boxes' objects; only the box's own threads; `ObjectSpace.each_object` and `_id2ref` refused; TracePoint sees only the box's frames; GC and JIT settings refused. |
| Crossing | arguments and results cross as copies (B3); the host passes only strings. |
| Environment | an `ENV` of the box's own (empty); the working directory is the project. |
| Budgets | CPU seconds per call (the hard clock) and allocation bytes per call, garbage included; past either the box is stopped. |
| Disk, open files | no budget of rws's own: the operating system's limits apply (rax-next 5.2). |
| Failing closed | `RWS::Guest.check!` refuses to run without a restricted `Ruby::Box`; there is no fallback to stock Ruby, no flag and no environment variable that turns the box off. |

The file gate works on Linux and macOS with `openat` and `O_NOFOLLOW`; CPU time is read with `thread_info` on macOS.

## 6. The driver and the frames

### 6.1 Boot

The host makes the box and evaluates `core/guest/driver.rb` and `core/guest/code.rb` (the `Code` queries) in it, then
`RWS::Driver.boot(project)`. The driver:

1. captures the methods it relies on as `UnboundMethod`s (`IO#flush`, `JSON.generate`, `Kernel#inspect`,
   `ObjectSpace.watch_writes`, `Ruby::Box::Image.dump`/`load`/`mark`, ...) and calls them with `bind_call`;
2. requires json, set, date, time, pp, stringio, strscan, digest, pathname, did_you_mean and box/image;
3. installs the `Warning.warn` capture, the definition hooks and `keep`;
4. marks what it made as the image's baseline (`Ruby::Box::Image.mark`), so the session's image holds only what the
   session's code made;
5. replies `boot` with the Ruby version, the platform and the boot's time.

The box's fd 0 is `/dev/null`, and fd 1 and 2 are pipes the host drains on threads; the host's own stdio moves to
copies of the original descriptors before the first box.

### 6.2 Frames

Each request and reply is one JSON object passed as a String through `Box#eval`, at most 64 MiB; image bytes are
base64.

| Frame | Direction | Fields |
|---|---|---|
| `boot` | box -> host | `ruby`, `platform`, `boot_ms`, `locals` |
| `run` | host -> box | `turn`, `code`, `soft_ms`, `value_chars`, `snapshot_ms`, `snapshot_bytes` |
| `result` | box -> host | `turn`, `status` (`ok`, `error`, `timeout`), `value`, `error`, `changes`, `warnings`, `losses`, `snapshot` (the image), `ms`, `allocated`, `locals`, `inventory`, `kept` |
| `load` | host -> box | `files` (the `.rws/*.rb` files to load), `soft_ms` |
| `loaded` | box -> host | `loaded`, `errors`, `ms` |
| `restore` | host -> box | `snapshot` (the image, base64), `kept` (the notes) |
| `restored` | box -> host | `failed` (what the image could not bring back, with the error), `ms`, `locals`, `inventory` |

A reply that is not a well-formed frame, or a driver that raises, stops the box and counts as `broken_frame` or
`died` (7.3).

### 6.3 Output attribution

The driver flushes `$stdout` and `$stderr` before it replies, and the host takes what the pipes hold. Anything a thread
of the LLM writes after its turn has ended is shown with the next turn, as background output.

## 7. A turn

### 7.1 Execution

The driver runs `TOPLEVEL_BINDING.eval(code, "turn-%04d.rb" % n, 1)`. The turn's value is kept as `_`; values of
earlier turns are not kept. A turn that raises keeps every change made before the exception (D-0017).

### 7.2 Changes

- **files written**: from the box's write journal, each path with its line counts (`lib/a.rb (+0 -1)`).
- **defined**: methods (owner, name, arity, `turn:line`), classes and modules, from the hooks, cross-checked with
  before and after diffs of `Object`'s methods and the top-level constants.
- **assigned**: new or rebound locals, main's ivars and top-level value constants with their class and size.
- **changed**: values whose objects the turn wrote in place (`ObjectSpace.watch_writes`), so `todos << x` counts as a
  change.
- **removed**: names that disappeared.
- **not kept across restarts**: what the image cannot keep (an IO, a thread, a mutex), in Ruby's words.

### 7.3 Budgets and kills

| Limit | Default | When it is reached |
|---|---|---|
| soft wall clock per turn | 60 s | the watchdog thread raises `RWS::TurnTimeout`; the turn ends as `timeout` and the session lives |
| hard wall clock and CPU per turn | soft + 10 s | the box is stopped |
| allocation per turn | 8 GiB, garbage included | the box is stopped |
| output kept per turn | 16 MiB per stream | the rest is counted and discarded |
| image | 512 MiB | names past the cap are reported as not kept |
| boot and restore | 30 s | the box is stopped and the call says so |

- The person can set any of them in `$RWS_HOME/config.json`; an unknown name or a bad value is an error.
- The agent may lower the soft budget for a call (`rws ruby --timeout S`), never raise it past the configured one.
- A kill ends the turn as `killed` (`hard_clock`, `cpu`, `memory`, `broken_frame`, `died`). The turn's session
  changes are lost: a new box is restored from the previous image. Its file writes stay journaled and can be undone.
- The soft clock lands late inside long C calls (100-300 ms measured [measured: E23]); the hard clock covers the rest.

### 7.4 The observation

Made by layer 3 (agents/lib/rws/agent/observation.rb) from the Result. Plain, short text in a fixed order; empty sections are left out:

```
files written: lib/a.rb (+0 -1)
turn 1 ok in 1.2 ms
=> {"lib/a.rb" => 1, "lib/b.rb" => 2} (Hash, 2 entries)
stdout (1 line):
scanned 2 files
defined: Object#todo_count/1 (turn-0001.rb:2)
assigned: todos (Hash, 2 entries)
```

- **The value** is rendered in the box by `PP.singleline_pp` into a buffer that stops at the limit (2,000 characters
  by default), so a huge value is never fully rendered.
- **The output** is cut to its first and last lines within 8,000 characters, with counts of what was left out. The
  whole output stays in a blob.
- **Every string from the box** is shown as data: invalid UTF-8 is replaced, and control characters other than newline
  and tab are escaped.

### 7.5 Errors

```
turn 2 error in 0.6 ms
KeyError: key not found: "lib/c.rb"
turn-0002.rb:1
    todos.fetch("lib/c.rb")
         ^^^^^^
Did you mean?  "lib/a.rb"
               "lib/b.rb"
```

The driver sends the error class, `detailed_message(highlight: false)`, the backtrace frames that belong to turns plus
the first frame outside them, and the node id of the innermost turn frame. The host finds that node in its Prism parse
of the journaled source and calls `ErrorHighlight.spot` on it. Syntax errors never reach the box.

## 8. Persistence and restore

### 8.1 Store

```
$RWS_HOME/                                  # default $XDG_DATA_HOME/rws or ~/.local/share/rws
  config.json                               # the person's limits (7.3)
  host.log                                  # the hosts' messages
  hook.log                                  # the hooks' errors
  projects/<name>-<hash>/                   # <hash>: first 16 hex digits of SHA-256 of the project's real path
    project.json                            # the project's real path
    lock                                    # flock, held by the host that owns the session
    journal.jsonl                           # the record of every turn
    blobs/<sha256>                          # code, output, values, errors, changes
    snapshots/<turn>.bin                    # the last images
    index.json                              # the summary the SessionStart hook prints
    edits/<box>/                            # the box's write journal: index and the previous contents
  archive/<name>-<hash>-<time>/             # sessions reset by rws reset
```

Files are created 0600 and directories 0700. Images, the index and `project.json` are written atomically.

### 8.2 Journal

Each record is one CanonicalJSON line with `v`, `n` (gapless), `t`, `at` and `sum` = `"sha256:" + hex(SHA-256(the
record without sum))`. A torn last line is cut, and the cut is recorded.

| `t` | Fields |
|---|---|
| `session_open` | `project`, `ruby`, `platform`, `rws_version` |
| `guest_start` | `reason` (`new`, `restore`, `kill`), the restore's failures and time |
| `knowledge_load` | `loaded`, `errors` |
| `turn_begin` | `turn`, `code_ref` |
| `turn_edits` | `turn`, `dir` (`edits/<box>`), `from` and `to` (the lines of that directory's index the turn wrote) |
| `turn_end` | `turn`, `status`, `code_ref`, `value_ref`, `output_ref`, `error_ref`, `changes_ref`, `snapshot`, `locals`, `losses`, `kept`, `ms`, `allocated` |
| `turn_killed` | `turn`, `limit`, `output_ref` |
| `turn_undone` | the turn and the paths put back |
| `session_reset` | `archive` |
| `tail_truncated` | `at_n`, `bytes` (the torn last line that was cut) |

The journal is the audit record of what the agent ran, what it saw, and what was kept. It is never replayed.

### 8.3 Edits and undo

The box journals each project path before its first write in a turn: a line of `edits/<box>/index`
(`N<TAB>kind<TAB>mode<TAB>path`) and, for a file or a link, a blob with its previous content or target. The host reads
those entries after each turn and journals `turn_edits`. `rws undo` puts back the paths of the latest turn with writes
that is not undone yet; again goes one turn further back. Nothing in an entry is trusted: an absolute path, a `..` or
a path under a link is refused.

### 8.4 Restore

A box is started and restored on the first call after the host starts, and after a kill:

1. The host makes a new box and boots the driver (6.1).
2. The driver loads `.rws/*.rb` in name order under the soft clock and marks them as baseline, so the session's own
   later definitions win; a file that raises is reported and the rest still load.
3. The driver loads the latest image into the box's `TOPLEVEL_BINDING`. Whatever it cannot bring back is reported.
4. The host journals `guest_start`; the next observation says what was restored and what was not.

The image is a cache of the session; `.rws/` is the layer the person can read, edit and commit.

### 8.5 One host per project

The host that holds `lock` owns the session, and every entry of the project reaches that host (D-0026). A second host
for the same project returns at once and its clients reach the first. A session that cannot take the lock (another
`RWS_HOME` setup racing on the same store) is ephemeral: it writes nothing to the store. A host never serves one: it
returns at once, and the entry says that the project's host did not start. The host exits after 30 minutes without a request (`RWS_HOST_IDLE_S`); the image keeps the session.

### 8.6 Reset

`rws reset` stops the box, moves the project's directory to `archive/`, and starts an empty session. Nothing is
deleted; the person removes archives.

### 8.7 Notes

`keep "note"` keeps a short note (a decision, where something is) in the session; the SessionStart hook prints the
notes, so the next session and the context after a compaction are told. `keep` lists them; `keep "note", drop: true`
removes one.

## 9. Determinism

There is no replay, so there are no pins: `Time`, `Random`, `SecureRandom` and the clock behave as in any Ruby. The
host keeps nothing that depends on the box's object ids, hash seeds or addresses.

## 10. Entries and setup

### 10.1 The command

```
rws ruby [-e CODE] [--timeout S]    run CODE (or stdin) in the project's session and print the result
rws undo [dir]                      put back the latest turn's writes
rws reset [dir]                     archive the session and start empty
rws stop [dir]                      stop the project's host; the next call starts one with the current code
rws hook session-start              the SessionStart hook: what the session holds and the .rws files (starts nothing)
rws setup codex|claude              install rws for an agent, for every project (setup and hook: layer 3)
rws setup claude --project [dir]    install rws for Claude Code in one project only
rws setup claude ... --handoff      also install the UserPromptSubmit hook that hands a large turn to a subagent
rws hook user-prompt-submit         that hook (D-0028)
rws doctor                          check the requirements and run a contained test turn
rws host PROJECT                    the host; entries start it
rws version                         print the version
```

The exit status is 0 when the turn is `ok` and 1 otherwise. When the host cannot be reached because an agent's
sandbox blocks the socket, the entry fails within a second and says how to let `rws ruby` run outside the sandbox.

### 10.2 Why a shell command

Every agent CLI can run a command, can let one command run outside its sandbox, and reads an instructions file. The
same measured tasks cost fewer tokens through `rws ruby` than through an MCP tool in both agents measured, and much
fewer in Codex, where the MCP server cost 25.6% more than plain [measured: G5']. A shell command also keeps rws free of
outside dependencies, as a gem that ships with Ruby must be (D-0027).

### 10.3 `rws setup`

What every agent needs, written by `rws setup <agent>` into the agent's own configuration; running it again rewrites
the same entries in place and keeps everything else:

| | Claude Code (`~/.claude`, or `CLAUDE_CONFIG_DIR`) | Codex (`~/.codex`, or `CODEX_HOME`) |
|---|---|---|
| run without a prompt, outside the sandbox | `settings.json`: `permissions.allow` `Bash(rws ruby *)`, `Bash(rws undo *)`; `sandbox.excludedCommands` `rws ruby *`, `rws undo *` | `rules/rws.rules`: `prefix_rule` for `rws ruby` and `rws undo` with `decision = "allow"` |
| the session summary | `settings.json`: a SessionStart hook running `rws hook session-start` | `hooks.json`: the same hook (Codex asks the person once to trust it) |
| what it is for | a marked section of `CLAUDE.md` | a marked section of `AGENTS.md` |

`rws setup claude --project` writes the same entries into the project's `.claude/settings.local.json`, which git
ignores (it names this checkout's path), and the guide into the project's `CLAUDE.md`. Codex has no per-project
rules.

Codex's sandbox denies `connect()` on Unix sockets unless the whole network is opened, so `rws ruby` must run outside
it; the box is the boundary either way [measured: Codex 0.174, `codex sandbox`]. Another agent needs the same three
things.

## 11. Security

| # | Threat | Mitigation | Residual risk |
|---|---|---|---|
| T1 | The LLM's Ruby reads or changes something outside the project, writes `.git/`, reaches the network, or starts a process | the box's gates in C (5), the escape suite (99 tests) and the fuzz test on Linux and macOS in CI | **a memory-safety bug in CRuby (parser, GC, Box, an extension) is an escape into the person's account: there is no second wall** (D-0025) |
| T2 | Prompt injection in project files steers the agent's Ruby | the box cannot reach the network or start processes; its writes are journaled and undoable; `.git/` is read-only | it can change the project's working tree within a call |
| T3 | Ruby reads secrets inside the project (`.env`) | the output goes only to the agent, which can read those files with its own tools anyway | the same as the agent's own read tool |
| T4 | Runaway code | soft and hard clocks, CPU and allocation budgets, a stop the box cannot catch; kill and restore | disk space and open files are bounded only by the operating system |
| T5 | The box attacks the host through its replies | JSON with size caps; no `eval`, `Marshal.load`, `send` or constant lookup of box data in the host; paths in replies are never opened; observation text is escaped | a bug in the host's JSON parser |
| T6 | LLM code crafts an image | only a new restricted box loads it, with the same rights as the code that wrote it | none beyond T1 |
| T7 | LLM code patches what the driver uses | captured methods (6.1); a broken reply stops the box; diffs check the hooks | a patched driver can lie about its own session's value and changes, which misleads only the same agent |
| T8 | Another local user reaches the host | the socket's directory must be a 0700 directory owned by the user, or the entry refuses | none for other users; any process of the same user can connect, as it could run `rws ruby` |
| T9 | Two hosts write the same store | `flock`; a session without the lock is ephemeral (8.5) | - |

Ruby is pinned to master's version, 4.1.0 (D-0030); the box Ruby is built from the `rws-master` branch, on ruby master.

## 12. Performance

- A call's own overhead is a socket round trip and a `Box#eval`: the turns above ran in 0.2 to 1.2 ms of Ruby time.
- The image: about 15 ms for a small session, 150-350 ms for 50,000 rows of data (Marshal of the same data takes about
  20 ms) [measured: rax-next 8, step 7]; this is the first place to optimize.
- A Prism parse: 0.13 ms [measured: X7].
- The cost that matters is the observation's tokens, which section 7.4 keeps small and G5' measures.

## 13. Testing and verification

- `make verify` is the one entrypoint: the Ruby pin, then every minitest file with warnings on, on the box Ruby with
  `RUBY_BOX=1`. Tests never call a real LLM or the network, and never touch the person's real store.
- **Containment**: `test/containment` runs real boxes against the denials (files outside, `.git/`, links, network,
  processes, loading) and the budgets, and the fuzz test runs 600 random gated calls on paths that try every way out,
  with a new seed every run. `make box-escapes` runs the escape suite of the box itself (`box/README.md`).
- **Driver, turns and observations**: frames, output attribution, kills at each limit, golden observations, errors
  with carets.
- **Persistence**: restore after a kill and a host restart, images, `.rws/` loading, edits and undo, reset.
- **Entries**: the host with concurrent entries and stop; `rws setup` for both agents; real Codex against a
  fake Responses API (`test/agents/codex_shell_test.rb`), so the rule and the sandbox are checked without a real model.
- CI (`.github/workflows/verify.yml`) builds the box Ruby and runs both on `ubuntu-24.04`, `macos-15` and `macos-26`.
- The English-only test stays.

## 14. Alternatives considered

- **A subset interpreter in the host**: rejected by D-0011. Without CRuby it is not Ruby.
- **A separate guest process under an OS sandbox** (bwrap, seccomp and a systemd scope on Linux, `sandbox-exec` on
  macOS): built and measured (the previous design); replaced by the box (D-0025) because it kept the project
  read-only, made state persist by re-running definitions, and needed a different sandbox per platform.
- **An MCP server as the entry**: built and measured; removed by D-0027 (10.2).
- **Full replay for restore**: its cost grows with all past compute and its results drift when files change.
- **A container or VM per session**: seconds to start, a daemon to install, a filesystem bridge for the project.
- **ruby.wasm**: `system` silently succeeded without running anything and memory was unbounded under Node; the
  wasmtime binding lagged security fixes [measured: E21].

## 15. History

The steps of the earlier plan (`docs/roadmaps/core.md`, C1-C11) built the OS-sandboxed guest, the session store, the
observation and an MCP plugin, and measured: rws's own loop with a local model used 53.8% fewer tokens than JSON tool
calling (C8); inside Claude Code as an MCP plugin it saved nothing on short tasks (C9); with Claude as the model of
rws's own loop it used 92.7% fewer tokens than Claude Code alone (C10). `rax-next.md` section 8 then replaced the
guest with the box, made state persist by images, and measured G5' inside the agents. The results are in
`experiments/*/results.md`.

## 16. Later

- Capabilities from the box to the host (a sub-LLM call for map-reduce over data, a web fetch), each with policy,
  approvals and the journaling of effects; each needs a decision.
- A faster image for large sessions (12).
- Portability beyond Linux and macOS.
- Removing the README's warning, which is the person's call.
- The ruby-core proposals (`ruby-core-proposals.md`), sent when the person decides.
