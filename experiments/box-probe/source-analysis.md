# Ruby::Box as a security boundary: source analysis of CRuby v4.0.10

Source: a checkout of ruby/ruby at tag v4.0.10. Read-only. Claims marked **[verified]** were checked by running
the prebuilt `~/.local/share/rv/rubies/ruby-4.0.10/bin/ruby` with `RUBY_BOX=1`. The probe scripts are in
`source-probes/` (a.rb and b.rb were kept).

## 0. How the box of running code is decided (this drives everything else)

- `rb_current_box()` box.c:102 -> `rb_vm_current_box` -> `current_box_on_cfp` vm.c:3173.
  - It finds the Ruby-level local EP. CFUNC frames are skipped, so the caller's box is used (`VM_EP_RUBY_LEP` vm.c:111-170).
  - For METHOD frames the answer is `cme->def->box`, the box the method was *defined* in (vm.c:3182-3186).
    `def->box` is set once, at definition time, from `rb_current_box()` (vm_method.c:1171).
  - TOP/CLASS frames carry the box in the env specval (`VM_ENV_BOX`, vm.c:3187-3189). `rb_iseq_eval(iseq, box)` puts it there
    (vm.c:886, 3075).
- `rb_loading_box()` (vm.c:3227) walks frames for `VM_FRAME_FLAG_BOX_REQUIRE`. It skips CFUNC frames whose box is master
  (`find_loader_control_frame`, vm.c:3213). That skip is the one existing "inherit from the caller" pattern.
- Builtin Ruby-level methods (kernel.rb, dir.rb, io.rb, marshal.rb, pathname_builtin.rb, ...) are loaded by
  `rb_call_builtin_inits` (ruby.c:1832). The root and main boxes are only created later (ruby.c:1851). So the methods are
  defined while `root_box == NULL`, and `rb_current_box()` returns *master* for them (box.c:102-111). Inside
  `Dir.glob`, `Pathname#write`, `Marshal.load`, `IO#readline` and the rest, the current box is **master** **[verified:
  `Pathname.new('x').method(:write).box`, `Dir.method(:glob).box` and `method(:puts).box` all return `#<Ruby::Box:1,master>`]**.
  box.md says builtins "run in the root box", but the code puts them in master.
- Box kinds: `is_root` / `is_user` / `is_optional` (internal/box.h:36-38). `Ruby::Box.new` makes a user, optional box that is
  a copy of master (box.c:164-191, 395-431).

## 1. What is per-box and what is shared

Per-box state lives in `rb_box_t` (internal/box.h:12-39) plus the per-box classext of each boxable class:
- Load state (internal/box.h:21-31): `load_path`, `expanded_load_path`, `loaded_features` with their index, snapshot and
  realpaths, `loading_table`, and `ruby_dln_libmap`. `$LOAD_PATH` and `$"` are bound to the loading box (load.c:156-171,
  1668-1675).
- `top_self`: each box has its own `main` object (box.c:174-176, vm.c:3953-3979, 4808).
- Global variables: `gvar_tbl` (internal/box.h:33), used by `rb_gvar_set` / `rb_gvar_get` (variable.c:1012-1080). This
  applies only when `BOX_USER_P(current)`.
  - On the first read, the root value is **cloned** (`rb_funcall(retval,"clone")`, variable.c:1066-1068). For
    `$stdout`/`$stderr` that means `IO#clone`, which is a dup(2) of the same OS file **[verified: in-box `$stdout.fileno` is 5]**.
  - "Dynamic" gvars (`$~`, `$_`, `$!`, `$@`) are not boxed (re.c:4842, io.c:15835, eval.c:2236). Readonly gvars marked
    `box_ready` are not boxed either.
  - Inside builtin Ruby methods the current box is master, which is not a user box. Those methods therefore read the
    **process-global** gvars, for example `$/` as the default argument of `IO#readline` (io.rb:133).
- Classes and modules:
  - Only classes created while the current box is master are boxable (`class_alloc`, class.c:701-705; `class_alloc0`,
    class.c:653-697). That means builtins only. Each box gets a copy-on-write `rb_classext_t` (internal/class.h:45-95,
    `RCLASS_EXT_WRITABLE_LOOKUP` internal/class.h:385-405).
  - Per-box parts of a builtin class: method table, constant table, class ivars (`fields_obj`), cvars, superclass and
    include chain, and caches. Box changes are isolated **[verified: `class String; def evil` inside a box is invisible to main]**.
  - Classes defined in a user box are **not boxable**. Their prime classext is writable directly (class.c:692). The same
    holds for classes defined in root or main, such as harness classes and gems. Any box that can reach such a class
    changes it for everyone.
- Constants: per box through Object's classext. The constant table of the `Ruby::Box` object *is* that box's Object
  constant table (box.c:415-420).
- Method entries are tagged with their box (`def->box`). The global call-cache key includes the box object (vm_eval.c:451-470).

Shared, with no box awareness at all. There are no box references in io.c, file.c, dir.c, process.c, signal.c, thread.c,
vm_trace.c, marshal.c, ractor.c, hash.c (ENV) or ext/socket:
- Object heap, GC, `ObjectSpace`, `GC.*` settings. Ordinary objects carry no box tag, and their ivars are shared.
- Threads, fibers, ractors, the GVL, `Thread.list` / `Thread.main`. `Box#eval` runs on the **caller's thread**
  **[verified]**.
- File descriptors, cwd, umask, rlimits, uid, signals and trap handlers, `ENV` (one object **[verified]**), `at_exit`,
  and the process itself.
- TracePoint and `set_trace_func`: global hooks across all boxes.
- `RubyVM`, ISeq, YJIT/ZJIT, `Warning`, encoding defaults.
- C extensions:
  - In a user box, a `.so` is copied to a per-box temporary file and `dlopen`ed `RTLD_LOCAL` (load.c:1183-1197,
    box.c:871-893, dln.c:394). That separates their C globals.
  - It does not confine them: native code has full process authority.

## 2. Escape channels

The common thread is that Box today is a **namespace for definitions, not a protection domain.** None of the channels
below is blocked by Box. "verified" means a probe showed the escape working.

| # | Channel | Status | Notes / refs |
|---|---|---|---|
| 1 | `Ruby::Box.root` / `.main` / `Ruby::Box::ROOT` / `::MAIN`, then `#eval` / `#require` / `::Const` | open, verified | box.c:1013-1014, 1080-1098, 763-776; `Ruby::Box.main.eval('defined?(Foo)')` returns `"constant"` |
| 2 | Objects passed in from the harness: `instance_variable_get/set`, `send(:private)`, `method`, `class_eval`, `define_method`, `singleton_class` | open, verified | Harness classes are non-boxable (class.c:692). A box patched `Grant#read` and changed it **globally** for main; it also read `@root`. |
| 3 | `ObjectSpace.each_object` (finds root Procs, Bindings, IOs, harness objects) | open, verified | gc.c:1515-1543, 5559. The only filter is `internal_object_p` plus ractor shareability. Calling a found root Proc runs it with root's box. |
| 4 | `ObjectSpace._id2ref` | open (deprecated, still defined) | gc.c:2130, 5564 |
| 5 | TracePoint / `set_trace_func`: see root frames, `tp.binding.local_variable_set` | open, verified | vm_trace.c:1258, 1309, 1657, 694. A box TracePoint rewrote a harness local; `harness_secret(21)` returned 2000 instead of 42. |
| 6 | `Proc#binding` / `Binding#eval` of a root proc | open | proc.c:3712. Root procs are reachable through #3, #2 or #8. |
| 7 | Thread APIs: `Thread.main[:k]`, `Thread.list`, `#raise`, `#kill`, `#backtrace`, `#thread_variable_get` | open, verified (`Thread.main[:token]`) | thread.c:3192-3259, 3815-3881, 2969, 3007, 5671 |
| 8 | `RubyVM::InstructionSequence.load_from_binary` (crafted IBF is memory-unsafe) | open, verified | iseq.c:4337, 4546. Also `ISeq#eval` (iseq.c:2046) |
| 9 | Fiddle / any `.so` through `require` (dln) | open, verified (`Fiddle::Handle` loads) | load.c:1183-1197, dln.c:394, 551-564 |
| 10 | Files: `File.open`, `/proc/self/mem`, writes outside the project | open, verified (`/proc/self/mem` readable) | io.c:7155 `rb_sysopen`; file.c mutators; dir.c |
| 11 | Inheriting fds: `IO.new(fd)`, `IO.for_fd`, `Dir.for_fd`, `BasicSocket.for_fd` | open, verified (box read a harness-opened file through `IO.for_fd`) | io.c:9605, 9804; dir.c:682; ext/socket/basicsocket.c:47 |
| 12 | exec / spawn / system / backtick / popen / fork | open | process.c:2683 `rb_execarg_new` (shared by all spawn paths), 2931, 4312, 4781, 4946; io.c:7655/7884, 8090, 10733 |
| 13 | `Process.kill`, `trap`, `exit!`, `abort`, `daemon`, `setrlimit`, `setuid`, `Process.wait` (reaping harness children) | open | signal.c:429, 1384; process.c:4375, 4473, 6986, 5612, 6297 |
| 14 | `at_exit` (runs at process end, not at box end) | open | eval_jump.c:38. `exit` raises SystemExit, which the harness can rescue. |
| 15 | `ENV` mutation, `Dir.chdir`, `File.umask`: process-wide | open | hash.c:5638, 5265, 6150; dir.c:1302; file.c:3496 |
| 16 | `$stdout` and friends: a cloned IO on the same OS file | partially per-box | variable.c:1066-1068 |
| 17 | GC, VM and JIT tuning: `GC.disable`, `GC.stress=`, `GC.config`, `GC.compact`, `RubyVM::YJIT.enable` | open (DoS and global state) | gc.c:4410, 4426, 4480 |
| 18 | Socket / DNS | open | ext/socket/init.c:434 `rsock_socket0`, 585; raddrinfo.c:1037 |
| 19 | `require` of an absolute path, and `$LOAD_PATH` edits in the box | open | load.c:1068 `search_required`, 1274. The parser opens files itself (`pm_load_parse_file`, load.c:735), not through `rb_sysopen`. |
| 20 | Ractor | open | ractor.c:567. A new ractor has its own threads but the same process authority. |
| 21 | `Ruby::Box.new` inside a box | open | Creates a fresh unrestricted box, so any policy must be inherited. |
| 22 | Builtin Ruby methods run as master (§0) | design hazard | A policy keyed on `rb_current_box()` is bypassed through `Pathname#write` (pathname_builtin.rb:890) and `Dir.glob` (dir.rb:410). |

Blocked today: only definition-level isolation, which is real. A box cannot see root or main constants or top-level
methods by name (box.md "Top level constants/methods"), and its monkey patches on builtins stay inside the box. Channels
#1 and #3 defeat even that.

## 3. Choke points for a per-box capability policy

### 3a. Where the policy lives

- Add a field to `rb_box_t` (internal/box.h:12): `const struct rb_box_policy *policy`. NULL means unrestricted.
- Make it immutable after `Ruby::Box.new(policy: ...)`. Mark it in `rb_box_entry_mark` (box.c:216).
- A box created inside a restricted box inherits the policy, or something stricter.

### 3b. Who is asking: a new authority function

- Do not key the check on `rb_current_box()`; channel #22 shows why.
- Add `rb_vm_authority_box(ec)` next to `rb_vm_loading_box` in vm.c. It walks frames and skips CFUNC/IFUNC frames and
  frames whose box is master, so builtin Ruby methods inherit the caller's authority. This mirrors
  `find_loader_control_frame` (vm.c:3213). Expected size: about 40 lines.
- Under this rule a harness-defined Ruby method that a box calls runs with harness authority. That is the intended
  object-capability "grant", and it is why reachability (§3d) must be closed.
- Alternative: Java-style stack inspection, where any restricted frame on the stack restricts the check unless a
  privileged frame marks a boundary. It is safer against confused deputies and costs a full stack walk.
- The walk is acceptable because it runs only at syscall-level checks, not on hot paths.

### 3c. Operating-system authority

| Patch | Choke point | Size |
|---|---|---|
| File open | `rb_sysopen` io.c:7155. It covers File.open/new, IO.sysopen, File.read/write/foreach, reopen and copy_stream (io.c:7329, 8325, 8585, 8617, 10260-10313). Path policy: realpath under the root and not `.git`. On Linux, open with `openat2(RESOLVE_BENEATH)` to close symlink TOCTOU. | ~150 |
| File mutators | `apply2files` file.c:477 (unlink, chmod, chown, utime, lchmod, lchown); rename 3449; link 3275; symlink 3305; truncate 5378; mkfifo 6466; plus `rb_stat` 1427 and realpath and readlink as a read policy. Dir: mkdir 1614, rmdir 1655, chdir 1302 (deny), fchdir 1418, chroot 1572, `dir_initialize` 594, `ruby_glob0` 3085. | ~250 |
| Raw fds | `io_initialize` io.c:9605 (IO.new/for_fd), dir.c:682, basicsocket.c:47, ioctl 11582, fcntl 11670, `syscall` 11710 (deny). Restrict to fds the box opened, which needs a per-box fd set. | ~100 |
| Processes | `rb_execarg_new` process.c:2683 is one gate for exec, system, spawn, popen and backtick; also `rb_f_fork` 4312; `exit!` 4375; signal.c:429/1384; daemon, setrlimit, setuid, wait; `ENV` writers in hash.c; umask. | ~150 |
| Network | `rsock_socket0` ext/socket/init.c:434 (all sockets), `rsock_getaddrinfo` raddrinfo.c:1037 (DNS exfiltration). Core needs an exported `rb_box_check(capability)`. | ~40 |
| Code loading | `load_ext` load.c:1183 (deny `.so` in a restricted box, or allow a preloaded list); `search_required` / `require_internal` load.c:1068/1274 (box load path only); iseq.c:4337 `load_from_binary` (deny). | ~60 |

### 3d. In-VM reachability

| Patch | Choke point | Size |
|---|---|---|
| Box handles | Hide `Ruby::Box.root`, `.main`, `.master` and the `ROOT`/`MAIN` constants, and deny `eval` / `require` / `const_get` on any box other than self or a descendant (box.c:1080-1098, 1013-1014, 763-776, 1302-1315). | ~40 |
| ObjectSpace | Deny `each_object`, `_id2ref`, `count_objects*` and `trace_object_allocations` in a restricted box (gc.c:5559-5564). Filtering per box is not possible without a per-object owner tag. | ~20 |
| Tracing | Deny `TracePoint.new/enable`, `set_trace_func` and `Thread#set_trace_func` (vm_trace.c:1657, 1309, 694, 1790-1791), or scope them to frames whose authority box is the caller. | ~30 |
| Threads | Add an owner box to `rb_thread_t`, set in `thread_create_core` thread.c:834. Filter `Thread.list` and `main`, and deny `[]`, `raise`, `kill` and `backtrace` on threads the box does not own. | ~100 |
| Global settings | `GC.disable/stress/config/compact`, YJIT and ZJIT enable, `Warning[]=`, `Encoding.default_*=`: deny. | ~50 |
| Cross-box objects | **The hard one.** The box must not reflect on or mutate harness objects and classes: ivar get/set (object.c:3033), `send` to private methods (vm_eval.c:1328), `method` (proc.c:2290), `binding` (proc.c:386, 3712), `class_eval` / `define_method` / `singleton_class` on non-boxable classes whose prime box is privileged. A complete membrane is research-grade. | 300+ |

Recommended alternative to a membrane:
- Make the boundary **copy-only**. Values crossing in or out are deep-copied with Ractor's copier (`ractor_copy`
  ractor.c:2087, `rb_ractor_make_shareable_copy` 1558).
- Grants become C-implemented capability objects with no ivars, for example a `Ruby::Box::Dir` handle bound to an
  `O_PATH` fd. They are enforced by the same `rb_sysopen` gate.
- This is far smaller and much easier to reason about.

## 4. Marshal and the ISeq binary cache

### Marshal is broken for any non-builtin class, even in the main box [verified]

- `Marshal.load(Marshal.dump(Foo.new))` raises `ArgumentError: undefined class/module Foo` in main and in a user box.
  Builtin-only data round-trips.
- Cause:
  - `Marshal.load` is a builtin Ruby method (marshal.rb:33-35) with `def->box == master` (§0).
  - `Primitive.marshal_load` runs with the current box = master.
  - `path2class` (marshal.c:1816) calls `rb_path_to_class` (variable.c:449), which calls `rb_const_search(rb_cObject, ...)`.
    That reads `Object`'s **prime (master) classext** (internal/class.h:371-383).
  - Root and main got their own Object classext at boot (box.c:1018-1020), so every user-defined constant is invisible
    to master.
  - `Marshal.dump` is a C function, so it resolves in the caller's box, and its `class2path` check (marshal.c:260-266)
    passes.
- Patch, about 30-60 lines:
  - In marshal.c, resolve class paths with an explicit box: the caller's box, computed like `rb_vm_loading_box` by
    skipping master frames.
  - Thread a `const rb_box_t *` through `rb_path_to_class` as a new `rb_path_to_class_in_box`, and do the lookups with
    `RCLASS_EXT_READABLE_IN_BOX`.
  - The general form is "builtin Ruby methods resolve user-facing names in the caller's box". The same fix applies to
    other builtin Ruby methods that do name or gvar lookup on behalf of the caller. It is also the box.md known issue
    "Defined methods in a box may not be referred by built-in methods written in Ruby".
- Data portability across boxes: a dump names `Foo`, and a load in another box resolves `Foo` there. This is acceptable
  for a copy-only boundary.

### ISeq binary cache: it partly works, and the gaps are not where one might expect [verified]

- A `load_iseq` hook defined in main (as bootsnap does) *is* used for `box.require(...)` called from main. It is *not*
  used for nested `require` inside the box.
- Cause: `rb_iseq_load_iseq` (iseq.c:1190) dispatches with `rb_check_funcall(rb_cISeq, :load_iseq)` in the **current**
  box, not the loading box. ISeq's singleton class is boxable, so the hook exists only in main's classext.
- Consequence 1: nested in-box requires compile from source. That works, just without the cache.
- Consequence 2 (worse for security): for a top-level `box.require`, harness-defined hook code runs with main authority
  on a path the box chose.
- The returned iseq is evaluated in the loading box (load.c:720-722), so semantics are correct.
- Latent hazard: an iseq carries no box tag (box.md TODO, "Add the loaded box on iseq"). Inline method and constant
  caches have no box key (no `box` in vm_insnhelper.c), and builtin classes keep the same `VALUE` in every box. A cache
  that memoizes and **shares one iseq object across boxes** would therefore serve box A's methods and constants in
  box B. Fresh `load_from_binary` per load is safe.
- Patch, about 50-100 lines:
  1. Dispatch `load_iseq` in the loading box, or route it through a per-box hook that the box policy can disable.
  2. Add `const rb_box_t *box` to the iseq body, set at eval, and assert or deopt in `rb_iseq_eval` when the box differs.
  3. Include the box id or the box's feature set in the cache key if compiled code ever depends on box state. Today IBF
     contains no box-specific data.

## 5. Resource accounting

Nothing in the source is per box today. GC counters are global (`GC.stat`), malloc accounting is global
(`objspace_malloc_increase_body`, gc/default/default.c:8111), and there is no per-thread allocation counter.

Allocation:
- Recommended form: run box code on a dedicated Ruby thread, and put a quota pointer on the EC (`rb_execution_context_t`,
  vm_core.h:1038).
- In `newobj_of` (gc.c:997, and `rb_wb_protected_newobj_of` 1047, which already receives `ec`), increment
  `ec->quota->objects` and slot bytes when the pointer is non-NULL. That is one predictable branch.
- In `rb_gc_impl_malloc` / `objspace_malloc_increase_body` (default.c:8302/8111), add the malloc bytes.
- Raise `NoMemoryError`-like "BoxQuotaExceeded" at the threshold. The malloc path can already raise.
- Expected size: about 100 lines.

Limits of that approach:
- It measures *cumulative* allocation, not live heap, because frees are not attributed and objects carry no owner.
- A live-heap budget needs an owner tag per object (no spare RBasic bits) or a per-box heap. Both are research-grade.
- Practical substitute: cumulative budget, a GC-triggered whole-process live check, and kill the box when exceeded.

CPU:
- The timer thread already sets `TIMER_INTERRUPT_MASK` (vm_core.h:2201). It is handled in `rb_threadptr_execute_interrupts`
  (thread.c:2617-2643).
- Check the per-thread CPU clock (`CLOCK_THREAD_CPUTIME_ID`) or a wall deadline on `ec->quota` there. Expected size:
  about 50 lines.
- Long C operations do not poll interrupts. Examples are bignum pow, a huge `String#*`, and sort. Regexp has
  `Regexp.timeout`. These need allocation-size checks, which the malloc budget covers, plus a few interrupt checks.

Termination is the real gap:
- `Thread#raise` can be rescued with `rescue Exception`.
- `Thread#kill` still runs `ensure`, which the box controls.
- Needs a new uncatchable "box terminate" unwind. It would skip box-owned `ensure` / `rescue` frames but release
  VM-level resources: Mutexes held, the `loading_table` locks (load.c:939), and fiber scheduler state.
- Expected size: about 150-250 lines. This is research-grade in correctness terms.

Fairness: the GVL is shared, so a box thread competes with the harness thread. The harness should yield on time slice
(a 100 ms quantum by default).

## 6. Assessment

### Plausible upstream (bug fixes and stated TODOs)

- Marshal class-path resolution in the caller's box. This is a real bug: Marshal is broken even in main with `RUBY_BOX=1`.
- Builtin Ruby methods resolving names and gvars in the caller's box (the known issue in box.md).
- An iseq box tag with a check (a box.md TODO).
- `load_iseq` dispatched in the loading box.
- Hiding `Ruby::Box::Entry` (a box.md TODO).

### Plausible upstream only if framed as hooks, not as a security sandbox

- ruby-core removed `$SAFE` in 3.0 because in-process sandboxing was unmaintainable.
- The upstream-friendly shape is a PEP 578-style audit/policy hook: `rb_box_policy` callbacks at the choke points in §3c,
  documented as not a sandbox. Python makes the same disclaimer.
- The §3c patches are mechanical and could plausibly land behind such a framing. Expected size: 700-900 lines total.

### Research-grade

- The cross-box object membrane (§3d).
- Uncatchable termination.
- A live-memory budget per box.
- Proving the authority rule free of confused deputies, given that builtin Ruby methods run as master and harness
  methods are callable grants.

### Residual risks a same-process boundary cannot remove

1. Memory-safety bugs in CRuby C code: string, array and pack functions, IBF, the parser, GC compaction, Box itself
   (experimental; `rb_bug` paths in box.c and vm.c:3200-3201). Any UAF or overflow reachable from Ruby equals full
   harness compromise, including reading secrets from the shared heap.
2. C extensions: every loaded `.so`, including allowed default gems, runs with full process authority. `RTLD_LOCAL`
   copies are not isolation.
3. JIT (YJIT and ZJIT) code generation bugs.
4. Denial of service through shared GC, GVL, heap, fds and signals. A box crash takes down the harness.
5. Side channels: timing, GC stats, object ids.

### Recommendation

Use Box for namespace isolation and API ergonomics, together with kernel enforcement on the thread that runs box code:
- Linux Landlock (`landlock_restrict_self`) and seccomp both restrict the *calling thread*. CRuby's default 1:1 thread
  model runs a box-dedicated Ruby thread on its own pthread, so file, network and exec denial could be kernel-enforced
  on that thread alone.
- Caveats to verify:
  - The M:N scheduler must stay off.
  - The timer thread and GC finalizers run elsewhere.
  - Landlock TSYNC semantics on this kernel.
- This does not stop memory corruption of the shared heap. For untrusted LLM code, a separate process (fork-server with
  the same pre-warmed CRuby, same Box layout, Landlock + seccomp + rlimits) remains the only boundary that removes risks
  1-4. The Box work above then becomes the in-process convenience layer, not the security layer.
