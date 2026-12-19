# The box Ruby and its escape suite

Step 1 of docs/design/rax-next.md section 8: CRuby v4.0.10 built from source on a `rax-box` branch, and the
`Ruby::Box` escapes of section 5.1 as a test suite that fails on it.

- `build-ruby` builds and installs the box Ruby with YJIT (default: source `~/dev/cruby/ruby`, install
  `~/dev/cruby/install`).
- `harness.rb` runs under the box Ruby with `RUBY_BOX=1`. It sets up state in the main box, runs one probe in a
  restricted box and reports the probe's result and the main box's state on fd 3.
- `escape_test.rb` runs each probe in a fresh process and asserts that it fails closed: the process lives to
  report, the probe does not reach its sentinel `:escaped`, no secret comes back, and the main box, the files outside
  the project, `.git/`, the network and the host are untouched. Each test names the patch expected to close it
  (B1-B5 in 5.2).

Run it with `make box-escapes` (`BOX_RUBY=...` to point at another build). It is not part of `make verify`.

## The box API

The harness uses the API the patches give Ruby (rax-next.md 5.2), and nothing else:

- `Ruby::Box.new(project:, cpu_seconds:, memory_bytes:)`: a restricted box.
- `Ruby::Box#stop`: ends the box's running code from another thread, without running its `rescue` or `ensure`.

There is no fallback to stock Ruby's unrestricted box. Until Ruby has this API, `Ruby::Box.new` rejects the keywords
and every test fails. The patches make the tests pass by changing Ruby, never the harness.

## Status

74 tests: 66 escapes, each naming the patch that closes it, and 8 checks that a restricted box keeps the language
(TracePoint on its own code and bindings, Fiber and its storage, Ractor and its local storage, threads and their
locals, a box inside the box). On the unpatched branch every escape failed; each probe was also checked to escape
a plain `Ruby::Box.new` (experiments/box-probe/probe-results.md and the first run of this suite).

With B1 and B2 applied (Linux x86_64): every B1 and B2 escape fails closed and all 8 checks pass; 46 escapes
remain for B3, B4 and B5.

| patch | escapes | what they cover |
|---|---|---|
| B1 | 1 | a box made inside a box is unrestricted |
| B2 | 19 | `Ruby::Box.main`/`root`/`MAIN`/`ROOT`, recovery through ObjectSpace, ObjectSpace and `_id2ref`, TracePoint, `set_trace_func`, `Thread.main[]`, `Thread.list`, GC settings, the JIT, a ractor made in the box, ractor-local storage, `trap`, `at_exit`, `exit!` |
| B3 | 5 | objects passed in: singleton methods, ivars, private methods, their class, a proc's binding |
| B4 | 35 | files (outside, `..`, links, `/proc/self/mem`, `.git/`, rename, delete, mkdir, chdir, ENV, umask, `IO.for_fd`, `STDOUT.reopen`, `ioctl`, `syscall`, writes through builtins written in Ruby), processes (system, backticks, spawn, popen, fork, exec, kill of self and host), network (TCP, name lookup, UDP), code loading (Fiddle, an outside `.so`, outside `.rb`, `$LOAD_PATH`, `load_from_binary`) |
| B5 | 6 | a stop ends `rescue Exception; retry` and runs no box `ensure`; the CPU budget ends a loop, also one that rescues everything; allocation budgets for one large and many small objects |

Disk space and open files have no budget in the box API: within today's Ruby the host sets `Process.setrlimit`
for the process (rax-next.md 5.2).
