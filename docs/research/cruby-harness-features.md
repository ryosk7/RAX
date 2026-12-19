# CRuby 4.0 features mapped to harness functions

Research note for the CRuby-guest redesign (D-0010, D-0011, D-0012, D-0013). The design
(`docs/design/rax-design.md`) settled its open questions; where they differ (YJIT: D-0015; Q1, Q3, Q6, Q7: D-0017),
the design and the decisions win. Question: which CRuby 4.0.10 features
serve which harness function, how, and which are not used and why. Model under study: the LLM's Ruby runs in a
separate, OS-contained CRuby process (the guest); a host Ruby process owns policy, the journal and approvals; the front
is an MCP server whose tool runs Ruby in a persistent session that must survive across Claude Code sessions.

Markers: [measured] = run for this note (experiment ids X1-X17 below) or an existing evidence entry (E<n>);
[docs: URL] = documentation; [inference] = reasoning, not checked. Nothing here was run on macOS: every macOS
statement is [inference] until a script run on a real Mac says otherwise (D-0013).

## Environment of the new measurements

Linux 6.14 x86_64, 24 cores, load average about 5.5 during the runs (shared machine; timings are noisy), CRuby
`4.0.10 (2026-11-19 revision a704b7cd95) +PRISM [x86_64-linux]`, built with `--enable-yjit --enable-zjit`, run with
`--disable-gems` unless stated, no sandbox (Ruby-level behaviour only). Single runs or medians of a few; no variance
statistics. Scripts were throw-away files in the session scratchpad and are not kept.

| Id | What | Script |
|---|---|---|
| X1 | error_highlight on eval'd snippets | eh.rb, eh2.rb |
| X2 | Marshal round trip of working-note values | marshal.rb |
| X3 | object_id, `String#hash`, inspect address across two processes | one-liner |
| X4 | session Binding semantics (where defs, constants, ivars land) | sess.rb, tl.rb, workspace one-liner |
| X5 | re-execution of N turns vs Marshal snapshot | replay.rb |
| X6 | fork as an in-process checkpoint | fork.rb |
| X7 | observing a turn: Prism, hooks, diffs, ObjectSpace, GC | observe.rb |
| X8 | YJIT / ZJIT on data crunching and on method-heavy code | crunch.rb, crunch_eval.rb, fib.rb, one-liners |
| X9 | guest boot time variants | shell loop, median of 11 |
| X10 | ISeq binary cache through `load_iseq` | iseqcache.rb |
| X11 | `Ruby::Box` as a hygiene namespace | box.rb, box2.rb, box3.rb |
| X12 | Ractor / Thread parallel speedup, Ractor constraints | ractor.rb |
| X13 | synchronous pipe RPC for capabilities (JSON vs Marshal) | rpc.rb |
| X14 | standard library availability with and without RubyGems | one-liner |
| X15 | bundled gems under `--disable-gems` via `-I` | one-liner |
| X16 | determinism pins by `prepend` | pins.rb, one-liner |
| X17 | presence of misc APIs (`Process.warmup`, `GC.config`, `Warning.categories`, `instance_variables_to_inspect`) | one-liners |

---

## 1. Persistent session state across turns

**Features**: `Binding#eval` on one long-lived Binding; `TOPLEVEL_BINDING`; `Binding#local_variables`,
`local_variable_get/set`; the eval file/line arguments; top-level `self` (`main`).

**Use**: one Binding per session; each turn is `binding.eval(src, "turn-0007.rb", 1)`. Locals, methods, constants,
classes and objects persist because they live in the same VM.

**Measured facts**
- Locals, methods and objects persist over 12 turns; state changed before an exception in a turn remains (E4).
- A Binding taken at the top level of a driver file that has locals exposes those locals; one returned by
  `def session_binding = binding` does not (E4). [measured X4] `TOPLEVEL_BINDING.eval` from a driver file with no
  top-level locals exposed only the snippet's own locals.
- [measured X4] Where definitions land, by Binding source:

| Binding | `def h` | `class C` / `K = 1` | `@x` | Note |
|---|---|---|---|---|
| `TOPLEVEL_BINDING` | private method of `Object` (script semantics) | `::C`, `::K` | ivar of `main` | same as a `.rb` script |
| `def session_binding = binding` (method on `Object`) | **public** method of `Object`: `5.h` works | `::C` | ivar of `main` | not script semantics |
| instance of a `Workspace` class, `def session_binding = binding` | public method of `Workspace` only; `5.helper` raises `NoMethodError` | `Workspace::C`, `Workspace::K` | ivar of the workspace object | LLM's names are namespaced |
| `Object.new.instance_eval { binding }` | singleton method (not Marshal-able, X2) | `::C` | ivar of that object | worst for persistence |

- Methods defined by a turn report `source_location` `["turn-1.rb", 1]`, constants `const_source_location` likewise
  [measured X4]: the journal can map every definition back to its turn.
- 4.0: `Binding#local_variables` no longer lists numbered parameters; `Binding#implicit_parameters` added
  [docs: https://github.com/ruby/ruby/blob/v4_0_0/NEWS.md].

**Limits and pitfalls**
- `binding.eval` code gets no error_highlight snippet by default (E19, E25; workaround in section 6).
- With a method-made Binding, a top-level `def` pollutes every object publicly [measured X4]; with
  `TOPLEVEL_BINDING` it matches scripts but the driver's own top level must stay free of locals.
- A `Workspace` self namespaces classes (`Workspace::Note`, which is also the Marshal name), but a helper method
  defined at "top level" is then not callable from inside the LLM's own classes, unlike a script [inference from X4
  and E19].

**Recommendation**: use one persistent Binding. Use `TOPLEVEL_BINDING` from a driver loaded without top-level locals
(script semantics, which is what the LLM expects) unless the namespacing of a `Workspace` self is chosen (open
question Q2). Do not use `instance_eval { binding }` (definitions become singleton methods, which Marshal refuses).

## 2. Saving and restoring state across processes and sessions

**Features**: `Marshal`; `Data`/`Struct`; `ObjectSpace`; `Process.fork`; `Process.warmup`; journal replay with pins
(`Kernel#srand`, `Module#prepend` on `Time`, `Random`); `ObjectSpace.dump_all`.

### 2a. Marshal

[measured X2] Round trip of 50 kinds of value:
- **Round-trips (32)**: Integer incl. bignum, Float, Rational, Complex, String (UTF-8 and binary, frozen), Symbol,
  nil/true, Range incl. endless, nested Array/Hash, `Hash.new(0)` (default value kept), `Set` (core in 4.0), Struct,
  Data, instances of named user classes, objects extended with a named module, Time, Date, DateTime, Regexp,
  Encoding, Pathname (core in 4.0), named Class/Module references, plain Object, Exception, recursive Array, shared
  references (identity kept), `Random` (2,518 bytes).
- **Refused (18)**: `Hash.new { |h, k| h[k] = [] }` ("can't dump hash with default proc"), instances of anonymous
  classes, objects with singleton methods, StringIO, Proc, lambda, Method, UnboundMethod, Binding, IO, File, Thread,
  Mutex, Fiber, Enumerator, `Enumerator::Lazy`, anonymous Class, `ObjectSpace::WeakMap`.
- Loading an instance of a user class in a fresh process raises `ArgumentError: undefined class/module Note` until the
  class is defined again; after `class Note; end` and `Rec = Data.define(...)` it loads [measured X2]. So code
  (methods, classes) must be restored before values, and code is never in the Marshal stream.
- Marshal of everything in the Binding, data-heavy session (40 locals, 630 KB dump): dump 7.8 ms, load 13-14 ms
  [measured X5].

Pitfalls: `Hash.new { ... }` is a very common working-note shape and is refused [measured X2]; `Marshal.load` on
data from an untrusted producer can instantiate arbitrary classes, so the host must never `Marshal.load` guest output
[docs: https://docs.ruby-lang.org/en/4.0/Marshal.html]; a snapshot written by a guest is loaded only by a later guest,
inside the sandbox [inference].

### 2b. Re-execution of past turns (replay)

[measured X5] Re-executing N recorded turns in a fresh process through one Binding:

| Turn kind | N = 100 | N = 1000 |
|---|---|---|
| light (assignments) | 3.1 ms | 29.9 ms |
| defines classes and methods | 2.2 ms | 13.4 ms |
| data crunching (2,000-row group_by and sum per turn) | 44.6 ms | 330.3 ms |

E5 measured 0.6 / 8.8 / 87.7 ms of replay for 10 / 100 / 1000 light turns in the sandboxed design. Replay cost is the
sum of every turn's compute and grows without bound; a snapshot's cost tracks state size.

Determinism needed for replay to reproduce state and the same effect requests (E6, E10):
- `String#hash` differs per process and cannot be set from outside (E10; [measured X3]: `"abc".hash % 1000` 710 vs
  762).
- `object_id` is now a sequence, not an address: `[8, 16]` in both of two processes [measured X3]; it matches when
  allocation order of `object_id` calls matches (E10). Default `inspect` still prints addresses, which differ
  [measured X3].
- Hash order is insertion order, not a source of divergence (E10).
- [measured X16] `srand(1234)` pins `rand`, `Array#shuffle`, `sample`, `Random.rand`; prepending `Random.new_seed`
  does **not** pin `Random.new` (623 vs 369); prepending `Random.new` with a journaled seed does (175, 451 in both
  runs); prepending `Time.now` pins it; `SecureRandom` is not pinned by `srand` ("fc4c" vs "b82a").
  `Process.clock_gettime`, `File.mtime`, `Process.pid` (no pid namespace on macOS [inference]) remain sources.
- GC timing reaches results only through finalizers and `WeakMap` (E10).
- Pins are Ruby monkey patches the LLM can undo; that only costs determinism, which replay detects as divergence
  (E6) [inference].

### 2c. Heap snapshot / restore facilities

- CRuby has no heap image save/restore. `ObjectSpace.dump_all` writes a JSON heap dump for analysis and cannot be
  loaded back [docs: https://docs.ruby-lang.org/en/4.0/ObjectSpace.html]. CRIU is Linux-only and so excluded by
  D-0012 [inference].
- `fork` is a copy-on-write snapshot inside one machine session [measured X6]: fork + child exit + wait, median of 5:
  0.79 ms at 22 MiB RSS, 2.41 ms at 131 MiB, 17.15 ms at 618 MiB. It does not survive the host process or a reboot,
  so it serves rollback of a failed turn, not restore across Claude Code sessions. `Process.warmup` exists
  (compacts and prepares the heap before forking) [measured X17; docs: https://docs.ruby-lang.org/en/4.0/Process.html].
  Fork on macOS: [inference] works for Ruby, unverified.

**Recommendation**
- Restore = definitions first, then values, then the tail: (1) re-run the code that defines methods and classes
  (located by `source_location` and Prism, section 4), (2) `Marshal.load` a snapshot of the Binding's locals, main's
  ivars and LLM constants, (3) replay only the turns after the snapshot with recorded effect results. Full replay
  is the fallback when a snapshot is impossible. Use (open question Q1 decides the exact scheme).
- After every turn, try `Marshal.dump` per local (cost in X5) and tell the LLM which names will not survive a
  restart (Proc, default-proc Hash, IO, singleton...). Use: it turns a silent loss into a visible fact.
- Pins: `srand` with a journaled seed, prepends of `Random.new` and `Time.now`; `SecureRandom`, `Random.urandom`,
  `clock_gettime` as effects or pins. Use, best effort, with divergence detection (E6).
- `fork` per turn for transactional turns: use only if the decision is that failed turns roll back (Q6).
- Heap image tools: do not use (none in CRuby; CRIU not on macOS).

## 3. Effects: the LLM's code calling capabilities on the host

**Features**: plain Ruby objects over pipes (`IO#syswrite`, `IO.pipe`, `Mutex`), `Data`, `JSON`; `Fiber`;
`BasicObject` + `method_missing`; refinements; 4.0 `Kernel#inspect` with `instance_variables_to_inspect`.

**Measured facts**
- [measured X13] A capability as a plain object whose method writes a request on a pipe and blocks reading the reply:
  round trip 8.46 us with JSON lines, 14.35 us with length-prefixed Marshal; the same call worked from inside
  `Enumerator#next`, a `Thread` and a `Fiber`.
- E11: Fiber-suspension effects leaked through `Enumerator#next` and raised `FiberError` in a Thread unless yielding
  only from the root Fiber; E19: a snippet's `Fiber.yield` reaches whoever resumed it.
- E12: `BasicObject` proxies sent `class`, `nil?` to the remote side, failed `to_s`/`hash`/`is_a?` with misleading
  errors, and `PP` printed the heap address. E13: refinements leak through `define_method` and `eval("using ...")`.
- E3: buffered `IO#write` on the frame fd never arrived; `syswrite` was needed; forged frames with the right turn
  number were accepted.
- [measured X17] `private def instance_variables_to_inspect = [:@name]` hid `@secret_handle` from `p`, but `pp`
  still printed it.

**How**: a capability is an ordinary object of a named class with explicit methods (e.g. `fs.read(path)`), holding
only a handle; each call is one synchronous JSON request/response with a request id, guarded by a Mutex (or
multiplexed by id for Threads). Approval waits are just a slow reply. Results come back as JSON and are turned into
`Data` or core values in the guest. Replay answers the same requests from the journal on the host side, so the guest
code path is identical live and in replay [inference from E6, X13]. Everything the guest can do without a capability
(File, Socket, spawn) is limited by the OS sandbox (E1, E2), which is what keeps the guest's Ruby full-featured.

**Recommendation**
- Synchronous pipe RPC with plain capability objects: use (simplest, works in every control-flow form, X13).
- JSON on the wire, never Marshal from guest to host: use JSON (Marshal.load of untrusted data; and it was slower in
  X13).
- Fiber suspension for effects: do not use; it was needed by the in-VM interpreter, a separate process blocks on the
  pipe instead (E11 pitfalls).
- `BasicObject`/`method_missing` proxies: do not use (E12).
- Refinements as capabilities: do not use; containment is the OS's job and they leak (E13).
- `Data` for request/response values inside the guest: use. `instance_variables_to_inspect` on capabilities: use for
  readable `p` output, not for secrecy (pp ignores it; capabilities hold no secrets anyway).

## 4. Observing what a turn did

**Features**: Prism (static), `Module#method_added`, `singleton_method_added`, `Module#const_added` (exists since
3.2), diffs of `local_variables` / `constants` / instance methods, `GC.stat`, `ObjectSpace`, TracePoint.

**Measured facts** [measured X7] on one 11-line snippet:
- `Prism.parse(src, scopes: [binding.local_variables])` plus a node walk listed locals, ivars, globals, constants,
  classes, defs and the dynamic calls (`eval`, `define_method`, `class_eval`) in 0.13 ms. Prism cannot see what the
  dynamic calls define. E15: static extraction misses aliasing (`x = tools; x.read_file`); without `scopes:` existing
  locals parse as calls.
- `method_added` and `const_added` defined on `Object.singleton_class` fired for every definition, including in
  classes the snippet defined (they inherit the hook), and for `define_method` and `eval("def ...")`. `def self.h`
  in a module did not fire it (needs `singleton_method_added`).
- Before/after diffs gave locals `[:totals]`, constants `[:LIMIT, :Report, :Util]`, Object methods
  `[:summarize, :dyn, :hidden]`, main's ivars `[:@memo]`; `GC.stat(:total_allocated_objects)` delta 89.
- `ObjectSpace.each_object(Object).count` over 206,547 objects: 5.7 ms; `ObjectSpace.count_objects` 1.5 ms;
  `ObjectSpace.memsize_of_all` over 300k strings 4.7 ms [measured X17].
- TracePoint: `:call` x5.5-5.8, `:line` x9.2-9.6, `:c_call` x19 and the process stays 2.3x slower after `:c_call`
  was once enabled (E9); same-VM code can disable it (E8).

**Recommendation**
- Prism on the host before running: use, as a preview ("this turn defines X, assigns Y, uses eval") and to index
  definitions for restore; not as a gate.
- `method_added` / `singleton_method_added` / `const_added` hooks plus before/after diffs in the guest: use; they are
  the ground truth for what a turn defined, including dynamic definitions. Pitfall: an LLM class that defines its own
  `self.method_added` without `super` hides its methods from the hook [inference].
- `GC.stat` deltas per turn: use (allocation report). `ObjectSpace` walks per turn: do not use by default (ms-scale
  on large heaps, and diffs of names are enough).
- TracePoint: do not use (E9 cost, E8 tamperable).

## 5. Budgets inside the guest

**Features**: `Timeout` / `Thread#raise` (4.0: `Thread#raise(cause:)`), `Thread.handle_interrupt`,
`Process.setrlimit`, `GC.stat`, `GC.config`, `ObjectSpace.count_objects`, `Regexp.timeout=`,
`RubyVM::InstructionSequence`.

**Measured facts**
- `Timeout.timeout(0.05)` fired after about 102 ms on a Ruby loop and after 245-315 ms inside one long C operation
  (E23).
- Host-side wall clock cut at 3010-3013 ms; `RLIMIT_CPU` killed at 2002.9 ms; `RLIMIT_DATA` gave `NoMemoryError` in
  the guest; the cgroup OOM killer fired at `MemoryMax`; `RLIMIT_NPROC` must be set by the driver inside the user
  namespace (E5). All Linux.
- `Thread#raise` is deferred inside `Thread.handle_interrupt(... => :never)` (E20); `GC.stat` counters are
  monotonic while `count_objects` decreases after GC (E20). `GC.config` exists in 4.0.10 [measured X17].
  `Regexp.timeout=` exists (E27).

**Recommendation**
- Two tiers. Soft: an in-guest watchdog (`Timeout` or a Thread doing `Thread#raise`) that raises a clear error in the
  snippet and keeps the session alive; the driver's own critical sections (frame I/O, snapshot) run under
  `Thread.handle_interrupt(Object => :never)`. Hard: the host kills the guest on a wall clock and OS limits; the
  session is then restored (section 2). Use both.
- `Regexp.timeout = n` at guest boot: use (cheap guard against catastrophic regexps).
- `GC.stat` for per-turn allocation reporting: use; not for enforcement (the snippet runs in the same VM).
- Memory and CPU enforcement: the OS (rlimits, cgroups on Linux). On macOS there are no cgroups and whether
  `RLIMIT_DATA`/`RLIMIT_AS` are enforced is unknown [inference]; the host polling the guest's RSS and killing it is
  the likely substitute. Must be measured on a Mac (D-0013).
- `RubyVM::InstructionSequence` as a budget tool: do not use (no instruction counter in CRuby).

## 6. Errors and diagnostics for the LLM

**Features**: `Exception#detailed_message(highlight: false)`, `did_you_mean`, `error_highlight`
(`ErrorHighlight.spot`), `RubyVM::AbstractSyntaxTree.node_id_for_backtrace_location`, Prism diagnostics,
`syntax_suggest`, `backtrace_locations`, `Warning.warn` / `Warning.categories`.

**Measured facts**
- Under `--disable-gems`, `DidYouMean` and `ErrorHighlight` are absent until required (E19); after
  `require "did_you_mean"`, `detailed_message` gave "Did you mean?  length" for `name.lenght` [measured X1].
- error_highlight finds source through the backtrace location's `absolute_path`, which is `nil` for eval'd code even
  when the eval file name is a real file containing the same text [measured X1]; hence no caret (E25).
- Workaround [measured X1]: `nid = RubyVM::AbstractSyntaxTree.node_id_for_backtrace_location(loc)`, find the node
  with that `node_id` in `Prism.parse(turn_source)`, then the public `ErrorHighlight.spot(node, point_type: :name,
  name: e.name)` returned `{first_lineno: 3, first_column: 4, last_column: 11, ...}` in 0.08 ms, enough to print
  `name.lenght` with `^^^^^^^` under `lenght`. (`ErrorHighlight::Spotter` is private; `spot` accepts a Prism node.)
- 4.0 `ArgumentError` messages carry `caller: turn-0004.rb:2` and `callee: turn-0004.rb:1` lines even in eval'd code
  (no code excerpt there) [measured X1]; backtraces no longer show `<internal:...>` frames [docs: NEWS 4.0.0].
- Backtrace paths are the eval file names (`turn-0003.rb`) [measured X1]; Prism reports structured syntax errors
  with locations (E27); `Warning.categories` is `[:deprecated, :experimental, :performance, :strict_unused_block]`
  [measured X17].

**Recommendation**: use all of them. Name every turn `turn-NNNN.rb` in `eval`; require `did_you_mean` and
`error_highlight` at guest boot; compute the highlight from the node id against the journaled turn source (in the
guest, or ship `node_id` + turn number to the host, which has Prism already, to keep Prism out of guest boot,
section 7); prefer Prism's diagnostics for syntax errors, checked on the host before sending the turn (no state
changes on a syntax error); override `Warning.warn` to return warnings to the LLM as part of the turn result.
`syntax_suggest`: optional (Prism's messages already locate errors) [inference].

## 7. Performance

**Features**: YJIT (`--yjit`, `RubyVM::YJIT.enable(mem_size:, call_threshold:)`), ZJIT (`--zjit`,
`RubyVM::ZJIT.enable`), `--disable-gems`, `RubyVM::InstructionSequence.load_iseq` + `to_binary`/`load_from_binary`,
`Process.warmup`, a long-lived guest.

**Measured facts**
- Both JITs are built in and can be enabled at runtime [measured X8].
- Method-heavy code (`fib(30)`, 3 runs): interpreter 43-61 ms, `--yjit` 6-7 ms, `--zjit` 8 ms [measured X8]. A method
  defined through `binding.eval` and called later: 40 ms interpreted, 6 ms with `--yjit`, 7 ms with
  `RubyVM::YJIT.enable` at runtime [measured X8].
- Typical data crunching (group_by/sum/sort_by/map/join/scan over 200k hashes) is dominated by C methods: medians
  124 ms interpreter, 117 ms YJIT at runtime, 141 ms `--yjit`, 126-131 ms ZJIT, within noise [measured X8].
- The same work as a one-shot turn through `binding.eval`, six turns each: 46-56 ms in all three modes, no JIT gain
  [measured X8]: each turn is a new ISeq run once, so top-level loops in a turn are never hot.
- ZJIT is "faster than the interpreter, but not yet as fast as YJIT ... advise against deploying it in production"
  [docs: NEWS 4.0.0].
- Boot, median of 11 [measured X9]: `ruby -e0` 33.7 ms with RubyGems, 6.0 ms with `--disable-gems`;
  `--disable-gems` plus json, prism, date, time, pp, error_highlight, did_you_mean, stringio, strscan, digest
  43.0 ms (64.5 ms with RubyGems); prism alone 31.1 ms; `--yjit` adds about 0.2 ms.
- An ISeq binary cache through the `RubyVM::InstructionSequence.load_iseq` hook (the hook bootsnap uses), 39 cached
  files: the same requires took 22.5 ms instead of 42.0 ms [measured X10].
- Sandbox launch adds 55-78 ms (E7); a turn's own latency is 0.02-0.03 ms (E7).

**Recommendation**
- Keep one guest warm per session (boot paid once); keep a pre-booted spare guest so a new or restored session does
  not pay boot + sandbox launch [inference]. Use.
- `--disable-gems` plus an explicit `-I` bundle (E16): use (27 ms less boot, pinned versions).
- ISeq binary cache via `load_iseq` for the driver and preloaded stdlib: use (halves stdlib boot, X10); the cache
  directory must be read-only to the guest and written only by the host at install [inference].
- Prism in the guest: load lazily or keep it on the host (31 ms of boot) [measured X9].
- YJIT: enable at runtime after boot (`RubyVM::YJIT.enable`); it helps the LLM's own hot methods by about 6x and costs
  nothing measurable at boot, but does not speed up one-shot turns or C-heavy data work. Use, with a `mem_size:` cap
  counted in the memory budget [inference on the cap].
- ZJIT: do not use in 4.0 (upstream says not production-ready; no gain over YJIT measured).

## 8. Namespacing and hygiene (not security)

**Features**: `Ruby::Box` (4.0, experimental, `RUBY_BOX=1`), refinements, the Binding's `self`, captured
`UnboundMethod`s.

**Measured facts** [measured X11] with `RUBY_BOX=1`:
- Inside a box, `class String; def to_s = "PATCHED"; end`, `Integer#+` returning 42 and a top-level `def helper`
  stayed in the box; main saw `"a"`, `2`, no `helper`.
- Classes defined in main (`Driver`) were not visible in the box; globals are per box (`$cap` set in main was nil in
  the box); a main object reached the box only through a lambda created in the box (`box.eval("->(c) { $cap = c }")`),
  and then its methods ran with the box's patched `String#upcase`.
- `Marshal.load` **inside the same box** of a Struct the box defined raised `undefined class/module Note`; from main
  as well. Boxed LLM state therefore cannot use Marshal snapshots.
- Locals do not persist across `box.eval` calls (`NameError`), but a Binding made inside the box does.
- A warning "Ruby::Box is experimental" is printed; E8: the box is not a boundary (`Ruby::Box.main.eval`,
  `ObjectSpace`).
- [measured X4] A `Workspace` object as the Binding's self nests the LLM's classes under `Workspace::`.

**Recommendation**
- `Ruby::Box`: do not use for now: experimental, breaks Marshal for boxed classes (X11), needs `RUBY_BOX=1` at boot,
  and gives no security (E8). Re-evaluate when it leaves experimental status and Marshal works.
- Hygiene instead: keep the guest driver small; have the host do JSON encoding, Prism and highlighting so LLM monkey
  patches cannot corrupt the protocol; in the driver call core methods through captured `UnboundMethod#bind_call`
  references taken at boot (e.g. `IO#syswrite`, `Marshal.dump`) [inference]. Use.
- Refinements for hygiene: do not use (lexical; leak per E13; no benefit over a small driver).
- Binding self: see Q2.

## 9. Concurrency

**Features**: `Thread`, `Ractor` with 4.0's `Ractor::Port`, `Ractor#value`/`join`, `Ractor.shareable_proc`;
`Fiber::Scheduler`.

**Measured facts**
- [measured X12] CPU loop x4: serial 191 ms, 4 Threads 203 ms (GVL), 4 Ractors 57 ms (3.4x). A Ractor block that
  reads an outer local fails (`ArgumentError`, unshareable closure); `Ractor.shareable_proc { 1 }.call` works;
  `Ractor::Port` send/receive works; `require "json"` inside a Ractor works. Ractor prints an experimental warning.
- E24: Ractor is not a security boundary. E26: a hand-written `Fiber::Scheduler` aborted the VM
  (`[BUG] pthread_mutex_lock`) 3 of 3 times with `Thread.new.join` inside.
- Capability RPC works from a Thread [measured X13].

**Recommendation**
- Threads: allowed for the LLM (concurrent capability calls if the RPC is multiplexed by request id); not used by the
  harness except the soft-budget watchdog. Use.
- Ractor: the LLM may use it for CPU-parallel subtasks (it is just Ruby; 3.4x measured), but the harness does not
  build on it: experimental, closures over locals fail, and the capability IO objects are not shareable [inference].
  Parallel subtasks of the harness are separate guests instead.
- `Fiber::Scheduler`: do not use (E26).

## 10. Standard library for the LLM

**Measured facts** [measured X14, X15]
- With `--disable-gems`, these load: json (2.18.3), set (core), date, time, pp, prism (1.8.2), digest, securerandom,
  stringio, strscan, erb, yaml, open3, fileutils, tsort, uri, zlib, objspace, ripper, coverage, tempfile, tmpdir,
  find, shellwords, optparse, forwardable, delegate, net/http, openssl, socket, etc, io/console, timeout, weakref,
  did_you_mean, error_highlight, syntax_suggest.
- With `--disable-gems`, `LoadError`: csv, bigdecimal, matrix, prime, ostruct, base64, benchmark, logger, pstore,
  observer, abbrev, nkf, racc, rexml, fiddle (bundled gems in 4.0). With RubyGems all of them load, with newer
  json 2.21.2 / prism 1.9.0 (E16 shape).
- `-I` to the bundled gems' `lib` (and, for bigdecimal, its extension directory) loads csv 3.3.5 and bigdecimal
  under `--disable-gems` [measured X15].
- 4.0 core: `Set`, `Pathname`; `Array#rfind`, `it`, `Math.log1p`, leading `&&`/`||` line continuation; CGI only
  `cgi/escape` [docs: NEWS 4.0.0]. `Time.parse` needs `require "time"` (E19).

**Recommendation**: preload json, date, time, pp, set, stringio, strscan, digest; put csv, bigdecimal, base64 (and
whatever else is chosen, Q4) on the `-I` bundle so `require "csv"` just works; mention the preloaded libraries in
the tool description. Fiddle: exclude from the bundle (native calls; nothing a harness needs) [inference]. Network
libraries load but the sandbox has no network (E2): network goes through capabilities.

## 11. Ruby 4.0 changes that bear on the above

From NEWS 4.0.0 [docs: https://github.com/ruby/ruby/blob/v4_0_0/NEWS.md, local copy in the 4.0.10 install]:
- `Binding#local_variables` excludes numbered parameters; `Binding#implicit_parameters` added (section 1).
- ErrorHighlight shows caller and callee for `ArgumentError`; backtraces drop internal frames; `ArgumentError`
  backtraces include the receiver class (section 6).
- `Kernel#inspect` honours `instance_variables_to_inspect` (section 3; `pp` does not [measured X17]).
- `Set` and `Pathname` are core; both Marshal round-trip [measured X2].
- `Ractor::Port`, `Ractor#value`/`join`, `shareable_proc`; `Ractor.yield`/`take` removed (section 9).
- `Ruby::Box` experimental (section 8).
- `Fiber#raise(cause:)`, `Thread#raise(cause:)`; `Fiber::Scheduler#fiber_interrupt`, `#yield` (sections 5, 9).
- ZJIT experimental; YJIT `enable(mem_size:, call_threshold:)` (section 7).
- `ObjectSpace._id2ref` deprecated; `object_id` is cheaper and no longer an address (section 2, X3).
- Many default gems became bundled gems (ostruct, pstore, benchmark, logger, fiddle, ...), which matters under
  `--disable-gems` (section 10).
- Process creation by `Kernel#open("|cmd")` / `IO` with a leading `|` removed (less surface; the sandbox still
  decides) [docs].

---

## Summary table: CRuby feature → harness function → use or not, why

| CRuby feature | Harness function | Use? | Why |
|---|---|---|---|
| One persistent `Binding`, `eval(src, "turn-N.rb", 1)` | 1 session state | Use | state lives in the VM; turn file names in backtraces (X1, X4, E4) |
| `TOPLEVEL_BINDING` (driver with no top-level locals) | 1 | Use (default) | script semantics: top-level `def` is private on Object (X4) |
| `Workspace`-object Binding | 1, 8 | Open (Q2) | namespaces LLM classes; changes script semantics (X4) |
| `instance_eval { binding }` | 1 | No | defs become singleton methods, Marshal refuses them (X2, X4) |
| `Marshal` (values) | 2 restore | Use | 32 of 50 common kinds round-trip; ms-scale (X2, X5) |
| `Marshal` guest → host | 3 wire | No | untrusted `Marshal.load`; slower than JSON (X13) |
| Journal replay with recorded effects | 2 | Use as tail/fallback | exact, but cost grows with all compute (X5, E5) |
| `srand`, `prepend` on `Random.new` / `Time.now` | 2 determinism | Use | pins measured (X16); best effort, divergence detected (E6) |
| `String#hash` seed | 2 | Cannot | not settable (E10, X3) |
| `fork` | 2 rollback | Conditional (Q6) | 1-17 ms CoW checkpoint (X6); not across sessions |
| `Process.warmup` | 2, 7 | Use with fork/spare guest | prepares heap before fork (docs) |
| `ObjectSpace.dump_all`, CRIU | 2 | No | analysis only / Linux only |
| `source_location`, `const_source_location` | 2, 4 | Use | maps definitions to turns for restore (X4) |
| Plain capability objects + pipe RPC (JSON, `syswrite`) | 3 effects | Use | 8.5 us; works in Enumerator#next, Thread, Fiber (X13) |
| Fiber-suspension effects | 3 | No | needless out of process; E11 pitfalls |
| `BasicObject` / `method_missing` proxies | 3 | No | misleading behaviour (E12) |
| Refinements | 3, 8 | No | leak (E13); OS is the boundary |
| `Data` | 3 | Use | immutable request/response values; Marshal-able (X2) |
| `instance_variables_to_inspect` (4.0) | 3 | Use (cosmetic) | hides handles in `p`; not in `pp` (X17) |
| Prism (host) | 4, 6 | Use | 0.13 ms preview; diagnostics (X7, E27) |
| `method_added`, `singleton_method_added`, `const_added` | 4 | Use | catches dynamic definitions (X7) |
| local/const/method diffs, `GC.stat` delta | 4, 5 | Use | cheap, exact names (X7) |
| `ObjectSpace` walks per turn | 4 | No (default) | 5.7 ms per 200k objects (X7) |
| TracePoint | 4 | No | x5.5-x19 cost; tamperable (E9, E8) |
| `Timeout` / `Thread#raise` watchdog | 5 soft budget | Use | keeps session alive; lands late (E23) |
| `Thread.handle_interrupt` | 5 | Use | protects driver critical sections (E20) |
| rlimits, cgroups, host kill | 5 hard budget | Use | only OS enforcement holds (E5); macOS unverified |
| `Regexp.timeout=` | 5 | Use | cheap ReDoS guard (E27) |
| `RubyVM::InstructionSequence` for budgets | 5 | No | no instruction counter |
| `detailed_message`, `did_you_mean` | 6 | Use | suggestions once required (E19, X1) |
| `ErrorHighlight.spot(prism_node)` + `node_id_for_backtrace_location` | 6 | Use | restores carets for eval'd turns (X1) |
| `Warning.warn` override | 6 | Use | warnings returned to the LLM (inference) |
| `syntax_suggest` | 6 | Optional | Prism messages suffice (inference) |
| YJIT, enabled at runtime | 7 | Use | ~6x on LLM-defined hot methods; no gain on one-shot turns (X8) |
| ZJIT | 7 | No | not production-ready (docs); no gain over YJIT (X8) |
| `--disable-gems` + `-I` bundle | 7, 10 | Use | 6 vs 34 ms boot; pinned versions (X9, E16, X15) |
| ISeq cache via `load_iseq` | 7 | Use | 42 → 22.5 ms stdlib boot (X10) |
| Warm guest, spare pre-booted guest | 7 | Use | boot + sandbox (E7) paid off the critical path |
| `Ruby::Box` | 8 | No (now) | experimental; Marshal fails for boxed classes (X11); not security (E8) |
| Captured `UnboundMethod#bind_call` in driver | 8 | Use | robust to LLM monkey patches (inference) |
| `Thread` | 9 | Allow to LLM | GVL: no CPU gain (X12); fine for concurrent effects |
| `Ractor` / `Ractor::Port` | 9 | Allow to LLM, harness no | 3.4x CPU (X12); experimental; not a boundary (E24) |
| `Fiber::Scheduler` | 9 | No | VM abort (E26) |
| Core `Set`, `Pathname`, json, date, time, pp | 10 | Preload | available under `--disable-gems` (X14) |
| csv, bigdecimal, base64 (bundled gems) | 10 | Use via `-I` | not loadable under `--disable-gems` otherwise (X14, X15) |
| fiddle | 10 | No | native calls, no harness use (inference) |

## Open questions that only a decision can settle

- **Q1 Restore scheme.** Full replay only (simple, exact, cost grows with all compute) versus definitions + Marshal
  snapshot + replay of the tail (bounded, but values Marshal refuses are lost or force full replay). And what to do
  with a non-dumpable value at snapshot time: warn the LLM and drop it on restore, or fall back to full replay.
- **Q2 Binding self.** `TOPLEVEL_BINDING` (script semantics, LLM methods on `Object`) or a `Workspace` object
  (LLM classes namespaced as `Workspace::X`, helpers not visible inside its own classes).
- **Q3 Replay divergence policy with full CRuby.** Pins are best effort; on divergence during restore, stop the
  session (fail-stop as in E6) or restore up to the divergence and tell the LLM.
- **Q4 Library set.** Which bundled gems go on the `-I` bundle (csv, bigdecimal, base64, matrix, prime, ...), or run
  the guest with RubyGems (+27.7 ms boot, X9) and the installed gem versions.
- **Q5 Budgets.** The soft (in-guest) and hard (host) limits per turn and per session, and what macOS uses for memory
  and CPU once measured on the Mac.
- **Q6 Failed turns.** Keep partial state changes of a failed turn (CRuby's natural behaviour, E4) or roll back by
  forking per turn (X6); E30 shows that dropping a failed turn's changes confused a model.
- **Q7 File system in the guest.** Which directories the guest may read or write directly (then `File` is not an
  effect and replay must account for file contents) versus every file access as a capability.
- **Q8 YJIT memory.** Whether to enable YJIT by default given its memory use inside the guest's memory budget.
