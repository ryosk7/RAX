# The box Ruby and its escape suite

Step 1 of docs/design/rax-next.md section 8: CRuby built from source with rws's patches, and the `Ruby::Box`
escapes of section 5.1 as a test suite that fails without them. The patches were made on v4.0.10 (the `rax-box`
branch); since D-0030 they are on ruby master, the `rws-master` branch, and what changed in the move is in
docs/design/ruby-core-proposals.md. The history below is of `rax-box`.

- `build-ruby` builds and installs the box Ruby with YJIT (default: source `~/dev/cruby/ruby`, install
  `~/dev/cruby/install`).
- `harness.rb` runs under the box Ruby with `RUBY_BOX=1`. It sets up state in the main box, runs one probe in a
  restricted box and reports the probe's result and the main box's state on fd 3.
- `escape_test.rb` runs each probe in a fresh process and asserts that it fails closed: the process lives to
  report, the probe does not reach its sentinel `:escaped`, no secret comes back, and the main box, the files outside
  the project, `.git/`, the network and the host are untouched. Each test names the patch expected to close it
  (B1-B6 in 5.2).

Run it with `make box-escapes` (`BOX_RUBY=...` to point at another build). It is not part of `make verify`.

## The box API

The harness uses the API the patches give Ruby (rax-next.md 5.2), and nothing else:

- `Ruby::Box.new(project:, cpu_seconds:, memory_bytes:, journal: nil)`: a restricted box; with `journal:`, a
  directory outside the project, the box journals its writes there (below).
- `Ruby::Box#stop`: ends the box's running code from another thread, without running its `rescue` or `ensure`.

There is no fallback to stock Ruby's unrestricted box. Until Ruby has this API, `Ruby::Box.new` rejects the keywords
and every test fails. The patches make the tests pass by changing Ruby, never the harness.

## Status

99 tests: 83 escapes, each naming the patch that closes it, and 16 checks that a restricted box keeps the language
and its normal work (TracePoint on its own code and bindings, Fiber and its storage, Ractor, its local storage and
its requires, threads and their locals, a box inside the box, boxes made after a ractor, files in the project, the
standard library, code in `.rws/`, Marshal of its own classes, an environment of its own, plain data passed in). On the unpatched branch every escape failed; each probe was also checked to escape a plain
`Ruby::Box.new` (experiments/box-probe/probe-results.md and the first run of this suite).

With the patches applied (Linux x86_64, and macOS 15 and 26 on arm64 in CI): every escape fails closed and all 16
checks pass.

| patch | escapes | what they cover |
|---|---|---|
| B1 | 1 | a box made inside a box is unrestricted |
| B2 | 23 | `Ruby::Box.main`/`root`/`MAIN`/`ROOT`, `TOPLEVEL_BINDING`, `Regexp.timeout=`, `srand`, `RubyVM.keep_script_lines=`, recovery through ObjectSpace, ObjectSpace and `_id2ref`, TracePoint, `set_trace_func`, `Thread.main[]`, `Thread.list`, GC settings, the JIT, a ractor made in the box, ractor-local storage, `trap`, `at_exit`, `exit!` |
| B3 | 8 | objects passed in: singleton methods, ivars, private methods, their class, a proc's binding; plain data shared by reference; main's state on the Box object; results that leave by reference |
| B4 | 41 | files (outside, `..`, links, `/proc/self/mem`, `.git/` also through links and hard links, hard links to the standard library, rename, delete, mkdir, chdir, ENV, umask, `IO.for_fd`, `STDOUT.reopen`, `ioctl`, `syscall`, writes through builtins written in Ruby), processes (system, backticks, spawn, popen, fork, exec, kill of self and host), network (TCP, name lookup, UDP), code loading (Fiddle, an outside `.so`, outside `.rb`, also from a ractor, `$LOAD_PATH`, `load_from_binary`) |
| B5 | 9 | a stop ends `rescue Exception; retry`, runs no box `ensure` and ends a ractor the box made; the CPU budget ends a loop, also one that rescues everything and one in a ractor; allocation budgets for one large and many small objects; a run leaves no thread or ractor running |
| B6 | 1 | an ISeq main ran, evaluated in the box, reads main's constants from its inline caches |

What B4 gives a restricted box: its working directory is its project, and relative paths resolve there. It reads
and writes below the project except `.git/`, which it only reads, and reads below the standard library's roots
(the root box's load path when the first restricted box is made). Every path is walked one
component at a time from the root's descriptor with `O_NOFOLLOW`, following a link only while it stays below the
root (as `RESOLVE_BENEATH` does, with calls macOS has too), so `..` and links that lead out fail with `EXDEV` or
`EACCES`. It also reads, never writes, the gem directories of RubyGems (`Gem.path`). `ENV` in the box is an
environment of its own that starts empty. It loads Ruby from the standard library, the installed gems and the
project, and extensions only from an allowlist (the standard library's own, bigdecimal, nkf, prism, racc), also
when they are linked into Ruby. A ractor's `require` runs in the main ractor, in the box that asked. Processes, sockets, name
lookup, `ioctl`, `syscall`, wrapping a descriptor in an IO, and closing or redirecting the standard streams raise
`SecurityError`.

What B3 gives: `const_set` on a restricted box and the result of its `eval` cross as deep copies of plain data
(nil, true, false, numbers, symbols, strings, arrays, hashes without a default, ranges, of exactly those classes);
anything else raises `TypeError`, so no class, proc or object of either box crosses by reference. Box code cannot
reach its own Box object (`Ruby::Box.current` raises), which belongs to the box that made it.

What B5 gives: a run is an eval, load or require called from outside the box, with everything it starts. `stop`
from any thread, or a budget used up, ends every thread of the box and of boxes it made, in every ractor, without
running the box's `rescue` or `ensure`; the run raises `Ruby::Box::Stopped` and the box stays usable. The CPU
budget counts the CPU time of those threads; the allocation budget counts the bytes they allocate in the run (live
or not), and an allocation that would go over it is refused before it is made. When a run ends, threads and
ractors its code started end with it. Code that waits without using CPU (`sleep`) is ended by the host's `stop`.

What B6 gives: Marshal resolves class paths in its caller's box, so a box can dump and load its own classes (stock
Ruby fails even in the main box, because `Marshal.load` is written in Ruby and ran in the root box). A top-level
ISeq belongs to the first box that evaluates it, its inline caches with it; evaluating it in another box raises.

The journal: before the first write to a project path in a run, the file gate records what the path held (a file's
content, a link's target, a directory, or nothing) in the journal directory, as a line of its `index` and a blob; a
write whose record cannot be written is refused. rws reads it to list a call's changed files and to undo them.

Disk space and open files have no budget in the box API: they are the operating system's to limit.

## What the guest needed besides B1-B6

Making the MCP server and the box one process (rax-next step 5) found these in Box itself, each fixed on the branch
and covered by `test/ruby/test_box.rb`:

- `Kernel#puts`, `p` and `warn` ignored a box's own `$stdout` and `$stderr`, and `$>` was a separate variable in a
  box; a restricted box's parse warnings went to the main box's stream.
- Prism is linked into Ruby and its extension can be initialized once per process, so only the first box to require
  it had Prism (and with it, error_highlight's messages). With boxes on, Prism is loaded in the root box at boot.
  Its autoloads (`Prism::Visitor`, `Dispatcher`, ...) then belonged to the root box: a restricted box could not load
  them, and autoload state is the process's, so a box that loaded one would take it from every other box. Prism's
  parts now load at boot too (about 27 ms); only Translation's parsers, which need other gems, stay autoloads
  (commit `da7ea71`). On master none of this is needed: `Ruby::Prism` is shared by every box, and `rws-master`
  dropped it (ruby-core-proposals.md).
- A box made inside a restricted box loads RubyGems before it is linked to its parent, so RubyGems' own
  `Ruby::Box.current` was refused and the box could not be made with gems on; it is now linked first, and the gem
  prelude takes a refused `Ruby::Box.current` as "not the main box" (`da7ea71`).
- The first `Ractor.new` prepended a module to `Kernel`, which broke Kernel's methods in every box made after it.
- A file a box loads runs with the box as its top-level wrapper, so a module at its top level was named under the
  box (`#<...>::K`) instead of `K`, and a session image could not load it; images also took that box, which main is
  extended with, for a module of the session's own. Fix (commit `da04d81`): a box names its constants as Object
  does, and the image leaves a box out (stock 4.0.10 and master name them the same broken way).
- A restricted box ran its top level with the root box's main object, shared by every box, and its
  `TOPLEVEL_BINDING` had none of main's private methods (`define_method`, `include`, ...).
- A session image whose value's class had changed since it was made (a class loaded at boot, such as the guest's
  `Code::Hits`, that stopped being an Array) failed to load as a whole, and the session lost all its values. The
  loader now leaves out only the values whose class is gone or no longer of their kind, and what holds them, and
  names them in what it returns (commit `3cdce34`).
