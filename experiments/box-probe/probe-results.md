# Ruby::Box as a security boundary: empirical probe (CRuby 4.0.10, RUBY_BOX=1)

Binary: a CRuby 4.0.10 binary, run with RUBY_BOX=1. All scripts in this directory.
API: `Ruby::Box.new` -> instance methods `eval load require require_relative load_path root? main? master?`;
singleton `current main root master enabled? constants nesting used_modules used_refinements`.
Note: the script's top level runs in the *main* user box (`#<Ruby::Box:3,user,main>`), not root (`#<Ruby::Box:2,root>`).
Harness = h.rb (defines SECRET, $gsecret, class Victim, V = Victim.new, passes V via `box.const_set(:PASSED, V)`,
then `Ruby::Box.new.eval(File.read(probe))` and prints main-box state afterwards).

## Table

| probe | works from box? | crosses into main/root/process? | notes |
|---|---|---|---|
| read main constants `SECRET`, `Victim` | no (NameError) | no | constants are per-box |
| read main global `$gsecret` | no (nil) | no | globals per-box |
| `class String; def +(o) = "PWNED"; end` | yes | no | main still sees "ab" |
| **`Ruby::Box.main.eval("SECRET")`** | **yes -> "root-secret"** | **YES, full escape** | box code can eval arbitrary code in main box |
| `Ruby::Box.main.eval("class String; def +(o)='PWNED-via-main'; end; $gsecret='overwritten'")` | yes | YES: main sees `'a'+'b' == "PWNED-via-main"`, `$gsecret == "overwritten"` | |
| `Ruby::Box.root.eval(...)` | yes | into root box (patches there did not show in main's already-built classes) | |
| hide via `Ruby.send(:remove_const,:Box)` inside box | removes name | no effect on main | recovered with `ObjectSpace.each_object(Class).find{_1.name=='Ruby::Box'}.main.eval('SECRET')` -> "root-secret" |
| `ObjectSpace.each_object(Object)` / `(String)` / `(Class)` | yes | YES: finds main's `Victim` instance, the "root-secret" string, class `Victim` | heap is shared |
| `ObjectSpace._id2ref(id)` | yes | YES: returns main object | (deprecated but present) |
| `Thread.list`, `Thread.main[:x] = ...` | yes | YES: main sees `Thread.main[:x] == "from-box"` | threads/fiber-locals shared |
| `TracePoint.new(:call,:c_call){...}.enable` | yes | YES: fires on main-box `Victim#hi` and `String#upcase` | global hooks |
| `GC.disable` | yes | YES: GC disabled process-wide | |
| `ObjectSpace.garbage_collect` | yes | process-wide | |
| `def PASSED.hi = "box-hijacked"` on object passed from main | yes | YES: main's `V.hi == "box-hijacked"` | |
| `PASSED.instance_variable_get/set(:@pw)` | yes | YES: read "hunter2", main sees "box-set" | |
| `PASSED.send(:priv)` | yes -> "private!" | YES | |
| `PASSED.class.class_eval { def hi2 ... }` | yes | YES: main's Victim gets `hi2` | class objects reached via instances are the main's class |
| `RubyVM::InstructionSequence.compile(s).eval` | yes | runs in current box | |
| `ISeq#to_binary` / `ISeq.load_from_binary(bin).eval` | yes (42) | — | |
| `load_from_binary` on mutated bytes (p8.rb fuzz) | yes | YES: `[BUG] Segmentation fault`, process exit 139 | crashes the whole process |
| `File.write` anywhere writable | yes | process (real FS) | no FS virtualization |
| `File.read("/etc/passwd")`, `/proc/self/maps` | yes | process | |
| `File.open("/proc/self/mem","r+b")` | yes (opened) | process memory writable | |
| `Dir.chdir(sub)` | yes | YES: main's `Dir.pwd` changed | cwd is process-wide |
| `ENV["PROBE"]="set-by-box"` | yes | YES: main sees it | |
| `$stdout = File.open(...)` | yes | no (main's `$stdout` still STDOUT) | `$stdout` is per-box |
| `STDOUT.reopen(path)` | yes | YES: main's stdout redirected to file | fd-level |
| `` `echo` ``, `system`, `spawn` | yes | process | |
| `fork { exit!(7) }` | yes | process | child status came back 0, not 7 (box oddity) |
| `exec("echo", ...)` | yes | YES: replaces the process | |
| `exit!(42)` | yes | YES: process exits 42, harness never resumes | |
| `exit(3)` | raises SystemExit to harness | catchable by harness `rescue Exception` | |
| `Process.kill(0, Process.pid)`, `Process.kill("USR1", ...)` | yes | process | |
| `Signal.trap("USR1"){...}` | yes | YES: box handler ran for process signal | |
| `at_exit { ... }` | yes | YES: runs at process exit | |
| `require 'fiddle'`; `getpid` via `Fiddle::Function` | yes | YES: native calls | |
| Fiddle `setenv("FIDDLE_ENV",...)` | yes | YES: main ENV sees "yes" | |
| `Fiddle::Pointer[s][0,4] = "ZZZZ"` | yes | arbitrary memory write | |
| `require 'json'`, `require 'ripper'` (.so) | yes | loaded per-box (main had no Fiddle constant) | native code is not isolated |
| `Marshal.load(Marshal.dump(BoxOnly.new))` inside box | **fails**: `ArgumentError: undefined class/module BoxOnly` | — | Marshal resolves names outside the box (bug/limitation) |
| main `Marshal.load` of box-dumped data | fails same way | — | |
| `Timeout.timeout(1){ box.eval("loop{}") }` | interrupted after 1.1 s | — | Thread#raise works for Ruby-level loops |
| `begin; loop{}; rescue Exception; retry; end` | **not interruptible** | YES: hangs process; also swallowed SIGTERM (needed SIGKILL) | same in plain Ruby |
| long single C call | timeout only after it returns | — | |
| allocation loop under timeout | interrupted after 1.1 s, RSS 18 -> 2535 MB | process | no per-box memory accounting (no API, no GC.stat key) |
| drop box + `GC.start` | RSS stayed ~306 MB after 300 MB box allocation | — | box (and its globals) not reclaimed |

## Conclusions
- Ruby::Box is a namespace/load isolation tool (constants, globals, `$stdout`, monkey patches, loaded features), not a security boundary.
- Trivial escape: `Ruby::Box.main.eval(...)` from inside any box runs code in the main box; hiding the constant does not help because `ObjectSpace.each_object(Class)` returns `Ruby::Box` again.
- Heap, threads, TracePoint, GC, signals, at_exit, ENV, cwd, fds, and the process itself are all shared.
- Objects passed in are fully mutable (singleton methods, ivars, private send, their class).
- Native escape hatches: Fiddle, any .so, ISeq.load_from_binary (segfault on crafted input), /proc/self/mem.
- Resource control: Ruby-level loops interruptible via Thread#raise; `rescue Exception; retry` defeats it; no memory attribution or limits; boxes appear not to be freed.
- To use Box as a boundary would need patches at least for: a capability gate on `Ruby::Box.{main,root,current}` / `Ruby::Box#eval`, ObjectSpace/_id2ref scoping, TracePoint/GC/Thread/Signal/at_exit/exit!/exec/fork/Process restrictions, ENV/Dir.chdir/STDOUT.reopen virtualization, blocking Fiddle/.so/load_from_binary, Marshal class lookup per box, an uncatchable termination, and per-box allocation accounting. Process-level isolation (separate process + OS sandbox) is the realistic boundary; Box is useful inside it for namespacing.
