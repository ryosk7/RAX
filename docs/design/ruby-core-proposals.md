# Proposals to ruby-core from the rax-box branch

Status: drafts, not sent. Each comes from a patch on the `rax-box` branch of CRuby v4.0.10 (which box/build-ruby built before rws moved to master) and
from the tests that patch added (`test/ruby/test_box.rb`, `test/ruby/test_objectspace.rb`). The order is the order
to send them: plain bug fixes first, then the features they make room for. Everything here was checked against the
released `ruby 4.0.10 (2026-11-19 revision a704b7cd95)` with `RUBY_BOX=1`.

## Checked against master (2026-12-23)

ruby-core takes changes against master, so each proposal was checked again on `ruby 4.1.0dev (2026-12-23T01:56:17Z
master 525c78703b)` with `RUBY_BOX=1`, by the reproductions below, before any patch is ported. Each was then looked up in master's history, its open pull requests and the 55 tickets on bugs.ruby-lang.org whose subject names Box.

| Proposal | On master |
|---|---|
| 1. Marshal and user classes | fixed on master (Bug #22090): dropped |
| 1, second half: a top-level ISeq keeps the inline caches of the box that first ran it | still there, for constants and methods both: an ISeq run in main returns main's constant in a box, and one run in a box makes main call the box's method. Same family as Bug #21362, where matz wrote that cache poisoning is a bug to fix; #21362's own case (builtins) no longer poisons on master, since builtins always run in the root box. Ported: branch `box-iseq-cache`, see below |
| 2. Kernel output and the box's `$stdout` | fixed on master another way (streams per ractor, see below): dropped |
| 3. The main object and `TOPLEVEL_BINDING` | in progress for files: pull request 18707 (Bug #22331, agreed at the Ruby::Box meeting of 2026-11-06, open) gives each box its own main as the self of the files it requires and loads. It leaves the self of `Ruby::Box#eval` and `TOPLEVEL_BINDING.receiver` unchanged, on purpose (checked on master with 18707 merged: both are still main's). Not ported now; the rest is a follow-up on #22331 once 18707 is merged |
| 4. A Ractor breaks later boxes | the crash is fixed on master (`RactorRequire` is gone); the require is not: in a Ractor, `require` and `Ruby::Box#require` load into the main box (Bug #22750, open, no fix yet). Ported: branch `box-ractor-require` of the fork, see below |
| 4b. Module names under the box | still there on master; fixed by pull request 18707, which stops wrapping a loaded file in the box (checked with it merged: `K`). Not ported |
| 5. `ObjectSpace.watch_writes` | a new feature; no ticket on it. To be ported |

New on master, not on 4.0.10: `$stdout = StringIO.new` in a box replaces main's `$stdout` too, and `$stderr` the
same; a plain global variable set in a box stays in the box. This is not a regression but a decision: commit
aca98ee9c7 (2026-09-17) marks `$stdin`, `$stdout`, `$>` and `$stderr` box-dynamic, as `$_` already was, to fix
Bug #21867 (with boxes on, `capture_io` in minitest and test-unit captured nothing; 26 RubyGems tests failed).
Its pull request says it changes the box semantics of the standard streams and asks the author of Ruby::Box to
review it; he approved it. So the standard streams are per ractor, not per box, on purpose. Two things are left,
neither a bug report: the Ruby::Box documentation in box.c still says a box's changes to global variables stay
in the box, without this exception; and the `rax-box` patch for proposal 2 (Kernel output reads the box's own
streams) would give both, capture and isolation. That is a design proposal, to be made only after reading the
discussion of Bug #21867, and only if a restricted box needs its own streams on master.

## 1. Bug: Marshal cannot load user classes when boxes are on (B6)

`Marshal.load` is a builtin written in Ruby, so it runs in the root box and resolves class paths there. With
`RUBY_BOX=1` it fails for every class defined outside the root box, the main box included:

```ruby
class Point; def initialize(x) = @x = x; end
Marshal.load(Marshal.dump(Point.new(1)))  # ArgumentError: undefined class/module Point
Ruby::Box.new.eval("class Q; end; Marshal.load(Marshal.dump(Q.new))")  # same
```

Fix (commit `3f8b279`, about 100 lines): `rb_box_of_caller()` finds the box of the Ruby frame that called the
builtin, skipping C frames and builtins written in Ruby, and `Marshal.dump`/`load` run in that box. The same commit
binds a top-level ISeq to the first box that evaluates it: its inline caches hold that box's constants and methods,
so evaluating it in another box raises instead of reading the first box's values.

## 2. Bug: `p`, `puts` and `warn` in a box ignore the box's `$stdout` and `$stderr`

```ruby
b = Ruby::Box.new
b.require("stringio")
b.eval('$stdout = StringIO.new; p :x; puts "y"; $stdout.string')  # prints x and y to the process, returns ""
```

`$stdout` is a per-box global, but Kernel output reads the ractor's copy. Fix (commits `260d6ac`, `00b1de6`): the
ractor's standard streams are looked up in the box of the caller, through a box key on the `$stdout`/`$>` and
`$stderr` variables.

## 3. Bug: all boxes share the main object and `TOPLEVEL_BINDING`

```ruby
b = Ruby::Box.new
b.eval("@x = 1")
instance_variables                             # => [:@x], set by the box on main's main
b.eval("TOPLEVEL_BINDING.receiver").equal?(self)  # => true
```

`vm_set_top_stack` uses the thread's top self for every box, and `TOPLEVEL_BINDING` is one constant. Fix (commits
`c483f06`, `f409c8a`, `320cec9`, `3b58aa6`, `4477e43`): each box has its own top self, with main's methods
(`define_method`, `include`, `public`, `private`, `using`), and its own `TOPLEVEL_BINDING`, labelled `<main>`.

## 4. Bug: creating a Ractor breaks every later Ruby::Box

```ruby
Ractor.new { 1 }.value
Ruby::Box.new  # NoMethodError: super: no superclass method 'require_relative' (from error_highlight)
```

The first ractor prepends `RactorRequire` to `Kernel`; boxes made afterwards copy a Kernel whose `require` chain no
longer reaches the box loader. A ractor's `require` also ran in the main ractor's box rather than the asking box.
Fix (commit `feb6ea1`): with boxes on, no prepend; the box loader sends a non-main ractor's `require` to the main
ractor, which runs it in the box that asked.

## 4b. Bug: a module at the top level of a file a box loads is named under the box

```ruby
File.write("k.rb", "module K; end")
box = Ruby::Box.new
box.load("k.rb")
box::K.name  # => "#<#<Class:0x...>:0x...>::K"; box.eval("module L; end; L.name") is "L"
```

`load_wrapping` runs the file with the box object as its top wrapper, and a box (a `Module`) has no name, so
`const_set` gives the module a temporary path under it. The constant is the box's top-level constant either way, so
its name should be `K`; code that finds a module by its name (Marshal, the box image) fails on the temporary one.
Same on stock 4.0.10 and master. Fix (commit `da04d81`): `const_set` and `rb_set_class_path_string` treat a box
object as Object when naming.

## 5. Feature: `ObjectSpace.watch_writes` (B8)

```ruby
ObjectSpace.watch_writes([todos, @log, LIMIT]) { run_user_code }  # => [true, false, true]
```

It says which roots had an object reachable from them written while the block ran: an element, an instance
variable, a character of a string, at any depth. A REPL or notebook can list what a cell changed in place, a test
runner can find tests that mutate shared fixtures, a snapshotting tool can skip values nothing wrote.

How (commit `dabc757`, about 180 lines with tests): the objects reachable from the roots at the start get
`RUBY_FL_WATCHED` (the unused bit 9); `rb_check_frozen`, which every mutation already calls, and the ivar fast path
test it next to `FL_FREEZE`, record the write and clear the bit. The walk stops at classes, modules, internal
objects and frozen objects' own state. Cost when unused: one more flag test on mutation paths that already test
`FL_FREEZE`; strings fold it into the existing `STR_UNMODIFIABLE_MASK` test. Open questions for ruby-core: the
name; whether extensions compiled against older headers (which inline the old `rb_check_frozen`) need a note;
nesting (today a second watch raises).

## 6. Feature: a restricted box (B1, B2, B4), as hooks first

The full restricted box (`Ruby::Box.new(project:, cpu_seconds:, memory_bytes:)`, about 1,500 lines over B1, B2, B4
and B5) is too large to propose at once. What ruby-core could take first is the two mechanisms it is built from,
each useful alone:

- **Authority by stack inspection (B1).** `rb_box_restricting()` returns the innermost box with a policy that has a
  frame on the current stack, so builtins, C functions and other boxes' methods called from that box act with its
  authority. This is the Java model; with no policy box on the stack it costs one flag test.
- **Audit hooks at the points that change process-wide state or reach the system (B2, B4)**, in the spirit of
  Python's PEP 578: a C callback with an event name, called before `Regexp.timeout=`, `srand`, GC and JIT settings,
  `trap`, `at_exit`, `exit!`, `Warning[]=`, default encodings, `ObjectSpace.each_object`, `_id2ref`, TracePoint
  outside the caller's frames, file opens (with the path resolved beneath a root, as `openat2(RESOLVE_BENEATH)` does on
  Linux), file mutators, `chdir`, `IO.for_fd`, `ioctl`, `syscall`, process creation, sockets, name lookup and
  extension loading. rws's box policy is one such callback; a sandboxing gem or an embedder would be others.

A lesson for where the file hooks sit: they must judge where a path ends up, not how it is spelled. rws's first
fuzz runs of the gates (random file calls on paths that try every way out) found a box changing `.git/` through a
link to it and through a hard link to one of its files, and a hard link that would give a standard library file a
writable name; the walk now reports where it ended, and a hard link's source is gated as a write (commit `6164ccb`).
The fuzz test runs in rws's CI on Linux and macOS.

Where each hook sits is in commits `e5c332e` (B1, B2) and `9f1137c` (B4). Not proposed: B3 (copy-only crossing),
B5 (budgets and an uncatchable stop) and the journal, which are policy rather than mechanism.

## 7. Feature: what a session image needs from the VM (B7)

`Ruby::Box::Image` (commit `9af949a`, a library of about 700 lines over 100 lines of C) dumps a box's session (top-level
locals, main's ivars, the classes, methods, constants and values its code made, procs with the environments they
close over) into one String and loads it into a new box. It runs on three small things the VM could offer on its
own, each useful to a REPL, a notebook or a debugger that wants to save a session:

- Source lines kept per box: a restricted box's code keeps its `script_lines` without the process-wide
  `RubyVM.keep_script_lines`, so a method or proc's source can be found by its node id.
- The locals of each environment level of a binding, with an identity for each level, so procs that share an
  environment are seen to share it.
- A method's kind and lexical nesting (`iseq` with its cref chain, `attr_reader`, `bmethod`, `alias`), and a proc's
  nesting.

Not proposed: the image format and its rules for what is the box's own code, which are rws's policy.

## What is not ready

- Portability beyond Linux and macOS: the file gate walks paths with `openat` and `O_NOFOLLOW` (commit `47d2ec8`,
  `56aafd4`) and CPU budgets read Mach's `thread_info` on macOS (`bf01e23`); rws's suites pass on Linux and macOS 15
  and 26, but the BSDs and Windows are not built or tested.
- A memory-safety bug in CRuby becomes an escape from a restricted box; ruby-core should hear that stated plainly
  with section 6, as it was the reason `$SAFE` was removed.

## The port of proposal 4: `box-ractor-require` (2026-12-23)

Branch `box-ractor-require` of github.com/ryosk7/ruby, on master 525c78703b, two commits:

1. Pull request 19605 as it stands (open since 2026-10-29, not reviewed): `Ractor._activated` defines its
   `require` in the caller's box, not in the master box. Taken unchanged, author kept, because the fix below is not
   enough without it.
2. `Require a Ractor's feature in the box that asked` (024fc3aadc): the Ractor records the box the feature is
   loaded into (`rb_loading_box()`), the main Ractor calls `require` on that box's top self in a frame of that box,
   as autoload does; `Ractor._require` is marked `caller_user_box`; the loaded-feature fast path looks at that box,
   not the current one. Four files, 80 lines; one test with the ticket's two forms, a feature the main box has
   already loaded, and the main box unchanged.

Checks: the test fails on master and passes on the branch; `make btest` 2163 pass; `make test-all` 42433 tests,
3 fail, the same as on master in this environment (two net/http Ractor tests that see a warning about `HTTP_PROXY`
in the environment, and a UDP socket test).

Found on the way, not in any ticket: on master, after the first `Ractor.new`, `require` and `autoload` in a box made
afterwards run the file in the master box, so what it defines is seen in every box, gems on or off. Pull request
19605 fixes this too, though its text does not say so. Its author has not been told yet.

Also found: with RubyGems on, `require` in a Ractor made in a box raises `Ractor::IsolationError`
(`RUBYGEMS_ACTIVATION_MONITOR`), on master as on the branch. Pull request 19605 says the same for boxes other
than the one that made the first Ractor, and leaves it.

## The port of proposal 1, second half: `box-iseq-cache` (2026-12-23)

Branch `box-iseq-cache` of github.com/ryosk7/ruby, on master 525c78703b, one commit, `Run a top-level
InstructionSequence in one Ruby::Box only` (e2c9bae1ae). Master keeps no box in an inline cache: it relies on each
ISeq running in one box, which holds for files (each box compiles its own) and for builtins (they run in the root
box). `RubyVM::InstructionSequence#eval` and the `load_iseq` hook are the two ways one ISeq reaches two boxes. The
commit records the box that first evaluates an ISeq in its `rb_iseq_variable` (allocated only when used, so other
ISeqs do not grow) and raises `RuntimeError` when another box evaluates it; with boxes off nothing changes. Six
files, 74 lines, the ZJIT bindings with the new field; one test: an ISeq main ran, then a box; one a box ran,
then main; one the hook hands to two boxes.

The choice to raise, not to run the ISeq in its first box, keeps every result that is right today and turns only
the wrong ones into errors; which of the two fits "no local rebinding" (matz in #21362) is for the Box authors.
rax-box raised `ArgumentError`; the branch raises `RuntimeError`, since the receiver is not an argument. The
containment case accepts any error.

Checks: the test fails on master in its three error cases and passes on the branch; the box, iseq, require,
autoload, ractor and coverage tests pass (578 tests); `make btest` 2163 pass; `make test-all` 42442 tests, the same
3 environment failures as on master.

Found on the way: on master, a `load_iseq` hook defined in a box is never called, and main's hook is called for
the files a box requires, with gems on or off. Bug #21339 (assigned) expects each box's own hook to be called, and
#21830 says a box's own decorations of loading should be used; so it reads as #21339 in a new form, not a decision.
Not fixed on that branch (it is assigned); its test defines the hook in main and in each box, so it holds either way. The
fix is its own branch, below.

## A stopgap for Bug #21339: `box-load-iseq-hook` (2026-12-23)

Branch `box-load-iseq-hook` of github.com/ryosk7/ruby, on master 525c78703b, one commit, `Call the load_iseq hook of
the box a file is loaded into` (869b8042e2). When `Ruby::Box#require` or `#load` is called from another box, load.c
now calls `rb_iseq_load_iseq` in the loading box, as `rb_vm_call_cfunc_in_box` does for the other loading paths, so
the hook that box defines is asked; with boxes off, or when the caller is the loading box, nothing changes. Two
files, 40 lines; one test: hooks in main and in a box, files from `box.require`, `box.load`, a require inside
`box.eval` and a require in main, each seen by its own box's hook.

#21339 is assigned to the Box author and has had no update since 2025-06-03. rws needs the fix to run its ISeq
binary cache in a box, so rws carries it as a stopgap: it stays its own branch, and when a fix
for #21339 lands on master the branch is dropped and the test is checked against that fix.

Checks: the test fails on master and passes on the branch; the box, iseq, require, autoload, ractor and coverage
tests pass (578 tests); `make btest` 2163 pass; `make test-all` 42439 tests, the same 3 environment failures as on
master.

## The port of proposal 5: `objspace-watch-writes` (2026-12-23)

Branch `objspace-watch-writes` of github.com/ryosk7/ruby, on master 525c78703b, one commit, `Add
ObjectSpace.watch_writes` (63ed9523ba). No ticket or commit on master proposes the same; three things changed
from the 4.0.10 patch:

- The flag. Bit 9 is `RUBY_FL_WEAK_REFERENCE` on master; the flag takes bit 10, which `FL_EXIVAR` left (removed
  2025-06), and replaces `RUBY_FL_UNUSED10` in the header, the YJIT and ZJIT bindings and tool/timeline.
  The bindings are edited by hand (a rename, and `RSTRING_DEPENDANT_MASK`, which now holds the flag through
  `STR_UNMODIFIABLE_MASK`): this machine has no libclang for `make yjit-bindgen`.
- The JITs. Both write some objects without `rb_check_frozen`, so the patch alone misses those writes. YJIT's
  ivar write after its shape guard and its Struct member write, and ZJIT's not-frozen guard, its array store, its
  optimized ivar write and its `String#setbyte` (through the string mask) now exit for a watched object, and the
  interpreter records the write. For ZJIT this is also needed for safety: it calls `rb_str_setbyte` as a call
  that cannot allocate, and recording a write allocates. Cost when unused: YJIT and ZJIT ivar writes load and test
  the flags word once more; the other guards only widen a mask they already test. 52 ZJIT snapshot tests change,
  only by the wider mask's name and value and by the new guard before an ivar write (checked line by line).
- Ractors. The running watch was one static variable; it is now Ractor-local, so two Ractors can watch at once.

Tests: the 4.0.10 test; one with two Ractors watching at the same time (fails with the static variable); one in
test_yjit.rb and one in ZJIT's codegen tests, each writing through a compiled ivar write, attr_writer, Struct
member and array element (and `setbyte` for ZJIT), which fail without the JIT guards.

Checks: `make btest` 2163 pass, also with `--yjit-call-threshold=1` (2160) and with `--zjit-call-threshold=1`
(2163); `make zjit-test` 2254 pass (built with rustup's Rust 1.100.1 in ~/.cargo, the system's 1.75 is too old
for ZJIT; it is passed only to this build's configure); `make test-all` 42448 tests, the same 3 environment
failures as on master.

Found in use (2026-12-25, `rws-master` 300d6f9ad6): a string that became a Hash key counted as written. `rb_fstring` gives back a
bare string's unused capacity through `rb_str_resize`, which prepares for a write. `rb_fstring` now takes the flag off
for that call. `rb_str_resize` itself still counts at an unchanged length: callers such as `StringIO#read` with a buffer
write to the string right after it.

Open for ruby-core, besides the earlier name, old headers and nesting questions: whether the flags load the JIT ivar
writes gain is acceptable, or the flag should instead live in the shape, which those writes already guard.

## The restricted box and the box image on master: `rws-master` (2026-12-23)

Branch `rws-master` of github.com/ryosk7/ruby, on master 525c78703b, 40 commits: PR 19605 and PR 18707 as they are,
the four port branches above, the 28 commits of rax-box (v4.0.10..rax-box) moved onto them, and one commit that
explains the restricted box without naming rws in its comments and tests. It is the CRuby rws
runs on from step 4d; the proposals are still cut from it one by one, so it is not a branch to propose.

Where master or PR 18707 already solves what a rax-box commit did, the commit keeps only what is left, often its
test:

- Prism. Master's `Ruby::Prism` (Bug #22379) is the parser built into the interpreter, autoloaded in the master box
  and shared by every box (Bug #22305, with autoloads now kept per box). Loading Prism and its parts in the root box
  at boot is dropped; a restricted box may load the extension of `Ruby::Prism` and of the bundled prism gem, and
  `Ruby::Box::Image` uses `Ruby::Prism`.
- The main object and module names. PR 18707 copies every box's main from main at boot and names a box's loaded
  modules as at the top level, so `box_copy_main_methods` and the `variable.c` and `proc.c` parts of the module
  names commit are dropped; their tests stay and pass. rws-master depends on PR 18707 for this.
- Plain-data copies across a restricted box are made as `Ractor#send` makes them (master's courier), after a check
  that every object is plain data.
- Budgets and stop, and the CPU time on macOS, follow master's lock rules: other Ractors' threads change only
  under their Ractor's lock, and one is interrupted through `rb_ractor_interrupt_exec`.
- Smaller changes follow master's internals: `static_ext_inits` is an embedded table, an ISeq's `base_label` is
  derived from its label, and the source lines a restricted box keeps are asked for in master's parse paths.

Two bugs found on the way, fixed on the branch with a test each that fails without the fix:

- `class_new` never made a class boxable, while `class_alloc` does when the master box makes the class. Since the
  master box autoloads `Ruby::Prism`, the classes of it that have a superclass (such as `Ruby::Prism::Node`) were
  shared by every box: a method one box defined there appeared in every box and the main box. Also on plain master;
  one line (`Copy a class the master box makes for each box that changes it`). A candidate for ruby-core.
- A restricted box in the main Ractor took the first value of its own `$stdout` from the variable every other box
  shares (master, Bug #21867), and `Kernel#puts` used that variable until the box read `$stdout`. With rws's host,
  which moves the main box's `$stdout` to a copy of the terminal, guest output reached the terminal. The box's
  streams now start from `STDIN`, `STDOUT` and `STDERR`, whichever path reads them first.

Two more found by rws's `make verify` on the branch (step 4d), fixed with a test each that fails without the fix:

- A thread a restricted box made reported the exception it died of with no frame of the box left, so the report
  went to the stream every box shares. It now goes to the box that made the thread.
- On master a native thread gets its id as it starts, so the CPU time of a thread the box had just made could not
  be read, and the budget, which counts unreadable time as used up, stopped the box. A thread counts once its start
  time is kept (`Count no CPU time for a restricted box's thread not started yet`).

Open, on master and on rax-box alike: when a box is stopped while a thread it made has not started, that thread
stays in the Ractor's set as running, with no frame, and the process waits for it at exit.

One choice to check with ruby-core: `Ruby::Box#eval` ran with the thread's top self, the main box's main, while a
file loaded into the box runs with the box's own; it now runs with the box's own. Master has no test or document
for either.

Checks: `make btest` 2163 pass; `make test-all` 42499 tests, the same 3 environment failures as on master; the
containment suite `box/escape_test.rb` 99 runs pass on an install of the branch. rws's own tests on that install
fail only where step 4d changes rws: the pinned version (doctor and containment tests), `Prism` where master has
`Ruby::Prism` (error_highlight on master spots `Ruby::Prism` nodes only), and `JSON.parse`'s `create_additions:`,
removed in json 3. The test reporter also wrote into the guest's pipe once a guest had started: on master `$stdout` is `STDOUT`
itself, which the host moves to that pipe, so test/test_helper.rb reports to a copy of it (step 4d).
