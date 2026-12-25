# rws (Ruby Workspace): design

rws gives coding agents a real CRuby to think in. An agent (Claude Code, Codex, any agent with a shell) runs
`rws` with Ruby on its standard input, and the code runs in a persistent session of CRuby (ruby master) that belongs to the
project. Locals, methods, classes, constants and procs stay for the next call, for the next agent session, and for
every agent working in the same project. In one call the agent's Ruby searches, reads, decides, edits and checks, and only what it prints
comes back into the agent's context. The code runs in a restricted `Ruby::Box` whose gates are in CRuby itself, on a
CRuby built with rws's patches (`box/`): it reads and edits the project except `.git/`, has no network, starts no
process, and every write is journaled so a call's edits can be undone.

This document says why rws is built as it is: what it is for, its parts and the rules between them, where the
boundary is and what it guards against, and what is left. How the code works is in the code and its tests.

## 1. Scope

rws works inside the agents people already use, and is built to become a feature of Ruby. The
central claim, measured: multi-step tasks in Claude Code and in Codex succeed at least as often with fewer tokens
with rws than without it. It holds on the measured tasks: Codex 18/18 in both arms with 12.0% fewer tokens, Claude
Code (Opus 5.5) 18/18 in both arms with 32.4% fewer tokens and 33.3% less reported cost (six multi-step tasks,
three runs each, 2026-12-19). A later comparison on other tasks, with smaller gains, is in the README.

Not goals:

- Network access and starting processes from the LLM's Ruby. The agent's own tools do those, under its permissions.
- Writing `.git/` from the LLM's Ruby: git history is the user's record.
- Capabilities that let the box call back into the host (an LLM call, a web fetch); each needs its own decision.
- A second wall under the box. Section 5 says what that costs.
- A JIT where LLM code runs. Windows. Several users.

## 2. Architecture

### 2.1 Components and layers

```
agent's shell ── rws <<'EOF' ───────┐   (runs outside the agent's sandbox: a rule or setting from rws setup)
               rws undo / reset ────┤
agent's SessionStart hook ─> rws hook session-start (reads index.json and .rws/)
Claude Code's PostToolUse hook ─> rws hook after-search (adds the definitions a grep did not show; no host)
                                    │ Unix socket /tmp/rws-<uid>/<hash>.sock (directory 0700, owned by the user)
                                    v
host: rws host PROJECT (CRuby built from rws-master, RUBY_BOX=1, trusted, the user's rights)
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

The code is in two layers. Layer 2, core/ (`RWS`, `core/lib/rws/`, the command `core/exe/rws`), is
the session: host, store, guest, driver and the commands `undo`, `reset`, `stop`, `doctor`, `host` and
`version`; `rws` without a command runs the code on its standard input and prints the output and `=> value`, or the error, as Ruby would. Layer 3, agents/
(`RWS::Agent`), is what agents need: `rws setup`, the hooks and the observation. The command loads it from any
`rws/extension.rb` on the load path or in an installed gem (`RWS::CLI.add_command`, `CLI.printer`); bin/rws puts
both on the load path. Layer 1 is the CRuby patches (`rws-master`, ruby-core-proposals.md).

The rules between the layers: layer 2 uses layer 1 and the standard library only, never names an agent, never reads
an agent's files and never formats text for a model; it answers with Ruby values, and a command over it prints them.
Layer 3 uses layer 2 through its public API, and layer 2 never requires anything from layer 3
(test/core/layers_test.rb checks both). Layers 1 and 2 are judged by whether they are natural as Ruby, not by token
counts; whether something saves an agent money is a layer 3 question, measured there. Code no layer uses is removed.

### 2.2 Trust boundaries

| Boundary | Trusted side | Untrusted side | What crosses |
|---|---|---|---|
| B1 the box | the host | the LLM's code, everything it computes, the driver once LLM code has run, images | code and limits in; JSON strings and output bytes out, each size-capped |
| B2 the project | - | file contents (may carry prompt injection) | read and written by the box, journaled |
| B3 the agent | the agent's permission system and the user | the agent's commands | Ruby on `rws`'s standard input; observations out |
| B4 the socket | the user's own processes | - | requests and replies; the directory is the user's alone, so another user cannot connect |

The box is untrusted as a whole: the driver's own module is frozen at boot, but once the LLM's code has run it can
patch the core classes and libraries the driver uses. The host never evaluates,
`Marshal.load`s or `send`s anything the box produced. It parses JSON replies with size caps and treats every field as
data (section 5). An image is loaded only into a new restricted box.

## 3. CRuby features and the harness functions they serve

Each harness function is done by CRuby's own machinery where possible.

| Harness function | CRuby feature | How |
|---|---|---|
| Containment | restricted `Ruby::Box` (B1, B2, B4) | authority by stack inspection; gates at the system call points in C |
| Budgets and kills | B5: CPU at the timer interrupt, allocation in `newobj_of` and malloc, `Ruby::Box#stop` | the stop unwinds to the box's entry without the box's `rescue` or `ensure` |
| Persistent state | the box's `TOPLEVEL_BINDING`, `Binding#eval(code, "turn-NNNN.rb", 1)` | a top-level `def` is a private method of `Object`; classes are top-level constants |
| Values and code across restarts | `Ruby::Box::Image` (B7) | one dump of what the session made, procs and methods as source in their nesting; nothing is run again |
| Large data across restarts | `Marshal`, `ObjectSpace.watch_writes` (B8), Prism | plain Arrays and Hashes of 5,000 objects or more are packs beside the image: written again only after a write, loaded when a turn's code names one or may reach any (`eval`, `binding`, a kept proc). Values that share an object share a pack; when something that is not plain data holds one of its objects, the values stay in the image |
| What a call changed | `method_added`, `singleton_method_added`, `const_added`; `ObjectSpace.watch_writes` (B8) | definitions from the hooks; values whose objects were written from the write barrier |
| Project edits and undo | the box's write journal (`journal:`) | each project path journaled before its first write in a turn |
| Syntax check, carets | Prism and `ErrorHighlight.spot` in the host | 0.13 ms parse; the caret drawn on the journaled source |
| Errors the LLM can fix | `detailed_message`, `did_you_mean`, `node_id_for_backtrace_location` | the driver sends the node id; the host draws the caret |
| Soft time budget | a watchdog `Thread` calling `Thread#raise`; `Thread.handle_interrupt` around the driver's critical sections | the turn ends with `RWS::TurnTimeout` and the session lives |
| A driver robust to monkey patches | `UnboundMethod#bind_call` on methods captured at boot | the driver's I/O, dumping and rendering ignore the LLM's patches |
| Concurrency for the LLM | `Thread`, `Fiber`, `Ractor`, `TracePoint`, nested boxes | allowed in the box and confined to it (B2) |

Not used: a JIT; `fork` per turn; pins of `Time` and `Random` (there is no replay); `ObjectSpace.dump_all`
and CRIU (not restorable, not on macOS).

## 4. The box

The box is a `Ruby::Box.new(project:, cpu_seconds:, memory_bytes:, journal:)` in the host's process. What each patch
does is in `box/README.md`; what the box guarantees:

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
| Disk, open files | no budget of rws's own: the operating system's limits apply. |
| Failing closed | `RWS::Guest.check!` refuses to run without a restricted `Ruby::Box`; there is no fallback to stock Ruby, no flag and no environment variable that turns the box off. |

The file gate works on Linux and macOS with `openat` and `O_NOFOLLOW`; CPU time is read with `thread_info` on macOS.

## 5. Security

| # | Threat | Mitigation | Residual risk |
|---|---|---|---|
| T1 | The LLM's Ruby reads or changes something outside the project, writes `.git/`, reaches the network, or starts a process | the box's gates in C (4), the escape suite (99 tests) and the fuzz test on Linux and macOS in CI | **a memory-safety bug in CRuby (parser, GC, Box, an extension) is an escape into the user's account: there is no second wall** |
| T2 | Prompt injection in project files steers the agent's Ruby | the box cannot reach the network or start processes; its writes are journaled and undoable; `.git/` is read-only | it can change the project's working tree within a call |
| T3 | Ruby reads secrets inside the project (`.env`) | the output goes only to the agent, which can read those files with its own tools anyway | the same as the agent's own read tool |
| T4 | Runaway code | soft and hard clocks, CPU and allocation budgets, a stop the box cannot catch; kill and restore | disk space and open files are bounded only by the operating system |
| T5 | The box attacks the host through its replies | JSON with size caps; no `eval`, `Marshal.load`, `send` or constant lookup of box data in the host; paths in replies are never opened; observation text is escaped | a bug in the host's JSON parser |
| T6 | LLM code crafts an image | only a new restricted box loads it, with the same rights as the code that wrote it | none beyond T1 |
| T7 | LLM code patches what the driver uses | the driver's methods captured at boot; a broken reply stops the box; diffs check the hooks | a patched driver can lie about its own session's value and changes, which misleads only the same agent |
| T8 | Another local user reaches the host | the socket's directory must be a 0700 directory owned by the user, or the entry refuses | none for other users; any process of the same user can connect, as it could run `rws` |
| T9 | Two hosts write the same store | `flock`; a session without the lock is ephemeral and writes nothing | - |

Ruby is pinned to master's version, 4.1.0; the box Ruby is built from the `rws-master` branch, on ruby master.

## 6. Alternatives considered

- **A subset interpreter in the host**: rejected. Without CRuby it is not Ruby.
- **A separate guest process under an OS sandbox** (bwrap, seccomp and a systemd scope on Linux, `sandbox-exec` on
  macOS): built and measured (the previous design); replaced by the box because it kept the project
  read-only, made state persist by re-running definitions, and needed a different sandbox per platform.
- **An MCP server as the entry**: built and measured; removed: the same tasks cost fewer tokens through
  the shell in both agents measured, and the MCP server cost 25.6% more than plain in Codex.
- **Code as an argument (`rws -e '...'`)** in Claude Code: measured; now for Codex only. The code is often about other languages'
  code, and one `'` in it broke the argument: edits of 2,000 characters were sent again. A heredoc brings it through
  unchanged, and is how Claude Code already runs Python. Codex never takes a command with a heredoc out of its sandbox.
- **Full replay for restore**: its cost grows with all past compute and its results drift when files change.
- **A container or VM per session**: seconds to start, a daemon to install, a filesystem bridge for the project.
- **ruby.wasm**: `system` silently succeeded without running anything and memory was unbounded under Node; the
  wasmtime binding lagged security fixes.

## 7. Later

- Capabilities from the box to the host (a sub-LLM call for map-reduce over data, a web fetch), each with policy,
  approvals and the journaling of effects; each needs a decision.
- A faster image for large data that is not plain (objects, or plain data that an object or a class holds): plain data
  is in Marshal packs beside the image.
- Portability beyond Linux and macOS.
- Removing the README's warning, once the box has had outside review.
- The ruby-core proposals (`ruby-core-proposals.md`), not sent yet; `30f181153b` (a restricted box may
  load `etc`, and `srand` in a box of a ractor) is still to be added there. Each must pass `make test-all` on its own.
- Layer 2 as a gem shipped with Ruby: a Ruby API first (open a session, evaluate, read the value, undo),
  with the command over it; undo and reset answering with values, not a message (`Session::Reply`); its own Rakefile
  whose `test` task runs layer 2's tests; documentation in RDoc.
