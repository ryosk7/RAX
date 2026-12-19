# RAX next: a Ruby code mode inside Claude Code and Codex, with `Ruby::Box` as the boundary

Status: proposed. It follows D-0023 (direction), D-0024 (edits allowed, Box is the boundary, no `rax run`) and D-0025
(MCP as the entry, a Ruby code mode, no OS layer under Box). Nothing here runs on people's projects until the Box
containment tests pass (section 7). Until then `rax-design.md` describes what is built.

## 1. What RAX is

People use Claude Code or Codex as usual. Each project has one CRuby, reached through one shell command, `rax ruby`
(D-0026, D-0027; this section first said one MCP tool, `ruby`). In one
call, the LLM's Ruby searches, reads, decides, edits and checks; the values, methods and knowledge it builds stay in
the project's CRuby for the next call and the next session. That is a code mode whose language is Ruby and whose
state persists, the pattern with the largest measured savings (Anthropic programmatic tool calling -37%, CaveAgent's
persistent runtime about -30%, Port of Context 19 turns to 4), and the one nobody has measured inside Claude Code
or Codex with a persistent runtime. RAX is a gem first and is shaped to become part of Ruby as irb did.

## 2. Why MCP, and what rides on it

D-0026 changes the entry: one host process per project owns the session, and every agent reaches it through the
shell command `rax ruby` (one allow rule per agent, AGENTS.md for what it is for). Codex's sandbox does deny
`connect()`, but a Codex rule with `decision = "allow"` runs `rax ruby` outside it. D-0027 then removed the MCP server
and the plugins: `rax ruby` cost fewer tokens than the MCP tool in Claude Code too, and `rax setup <agent>` writes the
rule, the hook and the guide. What follows is the reasoning behind D-0025, kept as it was.

- Codex's shell sandbox denies `connect()` on every socket and has no way for a plugin to put a command on PATH; a
  stdio MCP server is the only path that runs unsandboxed, needs no user configuration and stays alive [measured on
  Codex 0.174: `codex sandbox`; source `linux-sandbox/src/seccomp.rs`]. In Claude Code both work, but models given
  both pick the MCP tool (Scale Labs 2026), and the MCP server runs outside Claude Code's Bash sandbox.
- Tools: `ruby` (code, optional time budget) and `ruby_reset`. `ruby` is loaded upfront: `anthropic/alwaysLoad` in
  Claude Code; Codex reads the server `instructions`, and their first 512 characters must stand alone.
- Hooks carry context only: SessionStart says what `.rax/` and the session hold; before compaction the session keeps
  what the LLM marked to keep, so it is not lost with the context.
- Packaging: a Claude Code plugin and a Codex plugin (`plugin.json` + `mcp.json` + skills + hooks), both thin. The
  gem's core names no vendor. Codex 0.174 takes less from a plugin than this [measured]: it starts a plugin's stdio
  server in the session's directory and resolves `./` there, passes no plugin root and declares no MCP roots, so the
  server cannot both be found and know the project; it no longer runs plugin hooks (`plugin_hooks` removed), runs a
  hook from `hooks.json` only after the person trusts it, and cancels MCP calls in `codex exec` unless the server's
  `default_tools_approval_mode` is `approve`. The Codex plugin therefore carries the skill, and README adds the
  server with `codex mcp add` and the hook to `hooks.json`. Hook output is JSON `additionalContext`, which both
  read.

## 3. The Ruby the LLM writes

- The working directory is the project. The LLM reads and edits files with Ruby (`File`, `Dir`, `Prism` for code),
  within the grant of section 5: the project except `.git/`.
- Every write is journaled with the file's previous content. The tool's result lists the files changed with line
  counts, not their content. `rax undo` restores a call's writes.
- Discovery is by reflection, not long descriptions: the tool description is short; the LLM asks the session
  (`methods`, `source_location`, a `help` summary of `.rax/`).
- Knowledge is `.rax/*.rb`, loaded into the box at session start from cached ISeqs. The rest of the state lives in
  the box and persists by section 6.

## 4. The process

One CRuby process per Claude Code or Codex session: the MCP server and the harness in the main box, the project's
code in a restricted box (section 5). Two sessions on one project share the store, not the process (D-0017's lock
stays). The patched CRuby is built from `ruby/ruby` v4.0.10 with the patches of section 5; the gem checks for them
and refuses to run the box guest without them.

## 5. `Ruby::Box` as the boundary

### 5.1 What Box is today

Box separates definitions: constants, globals, `$LOAD_PATH`, monkey patches of builtin classes, `top_self` [measured:
probe on 4.0.10 with `RUBY_BOX=1`]. It protects nothing. From inside a box, all of these reach the main box or the
process [measured, and traced in the source: no box check in io.c, file.c, dir.c, process.c, signal.c, thread.c,
vm_trace.c, marshal.c, ractor.c, hash.c (ENV), ext/socket]:

- `Ruby::Box.main.eval(...)` and `Ruby::Box.root`, also when the constant is removed (ObjectSpace returns the class);
  `Ruby::Box.new` makes an unrestricted box
- objects passed in: singleton methods, ivars, private methods, their classes
- ObjectSpace, `_id2ref`, TracePoint and `set_trace_func` (a box rewrote a harness local), bindings of root procs
- `Thread.list`, `Thread.main[]`, `Thread#raise`; GC and JIT settings
- files anywhere, `/proc/self/mem`, `IO.for_fd`, `STDOUT.reopen`, `Dir.chdir`, ENV, umask
- exec, spawn, fork, `Process.kill`, `trap`, `exit!`, `at_exit`; sockets
- Fiddle and any `.so`; `ISeq.load_from_binary` (crafted bytes segfault the process)
- a `rescue Exception; retry` loop cannot be stopped from inside the process; allocation is not attributed

Builtin methods written in Ruby (`Pathname#write`, `Dir.glob`, `Marshal.load`) run as the master box, so a check
keyed on the current box is bypassed through them [traced: vm.c:3173, ruby.c:1832].

### 5.2 The patches

| id | patch | size (est.) | upstream |
|---|---|---|---|
| B1 | **Authority.** An immutable `policy` on `rb_box_t`, inherited by boxes created inside. `rb_vm_authority_box(ec)` finds the box that is really asking, skipping C frames and master-box builtins | ~100 lines | plausible (the builtin-box fix is a bug fix) |
| B2 | **Sealing.** In a restricted box: no `Ruby::Box.root`/`main`/`master`, and `ROOT`/`MAIN` are not in its view; boxes made inside inherit the policy; box code runs on a thread the box owns; `Thread.main`/`Thread.list`/`ThreadGroup#list` show only the box's threads, and other threads' locals, `raise`, `kill` are refused; ractor-local storage of a ractor the box did not make is the box's own; TracePoint and `set_trace_func` fire only for the box's frames; Ractor works and a ractor made in a box stays restricted; no `ObjectSpace.each_object`/`_id2ref`, GC settings, `trap`, `at_exit`, `exit!`, `Warning[]=`, default encodings; no JIT in a process with a restricted box | ~500 | as audit hooks; the Ractor-in-box crash fix is a plain bug fix |
| B3 | **Copy-only boundary.** Nothing from the main box enters by reference: arguments and results cross as deep copies (Ractor's `ractor_copy`). Grants are C objects with no Ruby-visible state | ~200 | research |
| B4 | **System gates.** Files: one gate in `rb_sysopen` with `openat2(RESOLVE_BENEATH)` from the project's directory descriptor (no `..`, no links out), plus the mutators (rename, unlink, mkdir, ...), `chdir`, `IO.for_fd`, `ioctl`, `syscall`. Processes: `rb_execarg_new`, fork, kill. Network: socket creation and name lookup. Code: `.so` loading only from an allowlist of the standard library's extensions, no Fiddle, no `load_from_binary`, `require` only from the standard library and `.rax/` | ~650 | as policy hooks |
| B5 | **Resources.** Allocation budget counted in `newobj_of` and the malloc path; CPU budget at the timer interrupt; **an uncatchable stop** that unwinds to the box's entry without running the box's `rescue` or `ensure` | ~350 | research |
| B6 | **Marshal and ISeq.** Resolve class paths in the caller's box; tag ISeqs with their box and key inline caches by box; run the `load_iseq` hook in the loading box | ~150 | plausible (Marshal of user classes fails under boxes today, even in main) |
| B7 | **Box image.** Dump and load everything reachable from a box's roots, procs and methods included, as one file; replaces Marshal snapshots plus re-running definitions | large | research |
| B8 | **Change tracking.** The objects a call wrote, from the write barrier, for the result's "changed" list | ~200 | plausible |

The Ruby API they give: `Ruby::Box.new(project:, cpu_seconds:, memory_bytes:, journal: nil)` makes a
restricted box whose file gates are rooted at `project` (and that journals its writes in `journal`), and `Ruby::Box#stop` ends its running code from another
thread. RAX uses only this API; there is no fallback to the unrestricted box of stock Ruby.

Disk space and open files get no budget in Ruby; whether Ruby should have one is for Ruby's committers. RAX sets
none of its own either: the box shares the host's process, so a process limit would bound the host too, and the
operating system's limits apply. B4 refuses `Process.setrlimit` in a restricted box.

B1, B2, B4 and B5 are the boundary. B6 makes the store work under boxes. B7 and B8 make state persist by Ruby's own
mechanisms instead of replay.

### 5.3 What no patch removes

A memory-safety bug in CRuby (parser, GC, Box itself, a standard-library extension, the JIT) becomes an escape
into the person's account: there is no second wall under the box (D-0025). Denial of service through the shared heap
and GVL is bounded by B5, not prevented. This is why Ruby removed `$SAFE` in 3.0; the difference here is that the
gates are in C at system-call level, not a taint flag checked in Ruby. To keep the exposed surface small: no
`load_from_binary`, no extension outside the allowlist, the JIT off in restricted boxes, and the parser run on the
code before the box sees it.

## 6. Persistence

- B7: one box image per session, written after each call; a killed call is undone by loading the last one into a
  new box. `Ruby::Box::Image` dumps the top-level locals, main's ivars, and the classes, modules, methods, constants
  and values the session's code made, procs with the environments they close over (shared as before), into one
  String; nothing is run again from the turns. Code is kept as its source (Ruby keeps a restricted box's source
  lines, and a method's or proc's node id finds its node) and evaluated again in its lexical nesting. What the
  driver made, and `.rax/` files, are marked as the baseline and left out; what cannot be kept (an IO, a thread, a
  mutex) is named as a loss.
- Knowledge (`.rax/*.rb`) is source the person can read and commit; the image is a cache of the session.

## 7. Verification

- The containment suite runs against the patched Ruby: every escape of 5.1 and every check of the current OS
  containment tests (read outside, write outside, `.git/`, network, processes, time, memory, disk) must fail
  closed, and a kill must stop `rescue Exception; retry`. The box guest is used on people's projects only after it
  passes on Linux and macOS.
- The gated surface is fuzzed (random Ruby against the gates) in CI. Done: `test/containment/fuzz_test.rb` runs 600
  random calls of the file, directory, IO, process, network and loading methods on paths that try every way out, with
  a new seed each run, in `make verify` on every CI system. Its first runs found that `.git/` could be changed
  through a link or a hard link, and that a hard link could give a standard library file a writable name; the gate now
  judges where a path ends up (CRuby `6164ccb`), and the escape suite holds those five ways.
- The token claim (G5'): multi-step tasks in Claude Code and in Codex succeed at least as often with fewer tokens with
  RAX than without it. The task set, runs and cost are shown to the person before any run.

## 8. Order of work

1. Build CRuby v4.0.10 from source with a `rax-box` branch; the escape probes of 5.1 as a failing test suite. Done:
   `box/` (`box/build-ruby`, `make box-escapes`); every escape failed on the unpatched branch.
2. B1 and B2, until the reachability escapes fail. Done: every B2 escape fails and the box keeps TracePoint,
   Fiber, Ractor, threads and nested boxes (`box/escape_test.rb`).
3. B4, until the file, process, network and code-loading escapes fail. Done: every B4 escape fails; the box keeps
   files in its project, the standard library, code in `.rax/` and an `ENV` of its own (box/README.md).
4. B5, until a kill stops any loop and the budgets hold. Done: `Ruby::Box#stop` and both budgets end the run's threads
   and ractors without the box's `rescue` or `ensure`, and the run raises `Ruby::Box::Stopped`.
5. B6; the store on boxes; the MCP server and the box in one process; edits with journal and undo. Done: Marshal
   resolves class paths in its caller's box and a top-level ISeq is bound to the first box that evaluates it (B6);
   the guest is a restricted box of the MCP server's process, the session's snapshots and restore run in it, and
   the box journals its writes, which `ruby_undo` and `rax undo` put back. The OS guest (bwrap, seccomp,
   sandbox-exec) is gone. macOS: the file gate walks paths component by component with `openat` and `O_NOFOLLOW`
   instead of Linux's `openat2`, a path is stat'ed by name in its directory (no `O_PATH` there), and CPU budgets read
   Mach's `thread_info`. The `rax-box` branch is published (github.com/ryosk7/ruby) and CI builds the box Ruby from it
   and runs `make verify` and the escape suite on Ubuntu 24.04, macOS 15 and macOS 26: all pass.
6. The Codex plugin; hooks; the G5' measurement.
   Done: the Codex plugin (the skill; README adds the server and the hook, see section 2), the SessionStart hook as
   JSON context, `keep "note"` for notes that survive compaction. G5' (`experiments/g5p/results.md`): in Claude
   Code equal success with 16.1% fewer tokens and 21.3% less cost; in Codex equal success with 58.6% more tokens,
   from more turns, so it does not hold there yet. Measured again: Codex spends those turns finding and reading the
   skill file; with the server alone the excess is +25.6%. Then D-0026: one host per project and the shell entry
   `rax ruby` for every agent. With it G5' holds in both: Codex equal success with 12.0% fewer tokens and fewer
   turns, Claude Code equal success with 32.4% fewer tokens and 33.3% less cost (MCP tool: 16.1% and 21.3%).
   Then D-0027: the MCP server and the plugins are gone; `rax setup claude|codex` installs everything.
7. B3, B8, B7; ruby-core proposals for B1, B6, B8 and the hooks of B2 and B4. B3 done: only copies of plain data
   cross (`const_set` in, `eval` results out), anything else is a `TypeError`; every escape of the suite fails.
   B8 done as `ObjectSpace.watch_writes(roots) { }`: a turn's reply lists the values it changed in place
   ("changed: todos (Hash, 3 entries)"). B7 done as `Ruby::Box::Image` (section 6), as source rather than binary
   ISeqs, which 5.3 keeps out of the box: the session's snapshot is the image, restore loads it, and the replay of
   definition statements is gone. A proc over a method's or a block's locals now survives a restart. An image costs
   about 15 ms for a small session and 150 to 350 ms for 50,000 rows, against about 20 ms for Marshal of the
   same rows. The proposals are drafted in `ruby-core-proposals.md`; the person chose not to send them this time
   (2026-12-19), so they stay drafts for a later round.
