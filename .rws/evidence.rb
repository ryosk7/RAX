# frozen_string_literal: true

# Evidence: what was measured, kept as Ruby (D-0034, D-0035). The records themselves (docs/design/evidence.md, the
# probes of docs/research/cruby-harness-features.md, experiments/) are not in the repository's tree; each item names
# where its record stands in git (`source`, "commit:path" or "commit:path:line", read with `git show commit:path`).
# The runs are summed up here with their question and answer, the entries (E1...) with their result, the probes
# (X1...) with what they tried.
#
#   Evidence.list                    one line each; Evidence.runs, .entries, .probes for one kind
#   Evidence["G5'"], ["E27"], ["X7"] one; .result, .source; Evidence.search(/Codex/) finds by any text
#   Evidence.check                   every id the current docs cite exists
module Evidence
  # A run of an experiment, summed up by hand. `holds` says whether the design that was measured is still rws's.
  Run = Data.define(:id, :date, :source, :question, :answer, :holds) do
    def to_s = "#{id} (#{date}#{holds ? '' : ', a design since removed'}): #{answer}"
    def result = answer
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  # An entry of evidence.md. `old` when that file said it measured the old guest design.
  Entry = Data.define(:id, :title, :source, :old, :result) do
    def to_s = "#{id} (#{old ? 'old guest design' : 'evidence'}): #{title}"
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  # A probe of cruby-harness-features.md (Ruby 4.0.10, Linux); its results are in that record.
  Probe = Data.define(:id, :what, :source) do
    def to_s = "#{id} (probe): #{what}"
    def result = "see #{source}, where [measured #{id}] marks each result"
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  RUNS = [
    Run.new("s9",
            "2026-12-18",
            "e984bd1796cb:experiments/s9/results.md",
            "Does the subset interpreter beat JSON tool calling on a local model (12 tasks, Qwen 27B)?",
            "11 of 12 against 10 of 12, 5.2% fewer tokens (48,702 against 51,393); without an example reply every " \
            "task failed on the output format (E30)",
            false),
    Run.new("c8",
            "2026-12-19",
            "e984bd1796cb:experiments/c8/results.md",
            "The same tasks with the CRuby guest in place of the subset interpreter",
            "11 of 12 against 10 of 12, 53.8% fewer tokens (23,725 against 51,393); the baseline's failures were " \
            "arithmetic done by the model",
            false),
    Run.new("c9",
            "2026-12-19",
            "e984bd1796cb:experiments/c9/results.md",
            "Does the plugin's ruby tool (MCP) save tokens inside Claude Code, on 11 small tasks?",
            "no: first the tool was not used (6.0% more tokens); presented upfront (D-0022) it was used and cost " \
            "12.1% more tokens, as each ruby turn replaced a Read or Grep of similar size",
            false),
    Run.new("c10",
            "2026-12-19",
            "e984bd1796cb:experiments/c10/results.md",
            "C9's tasks through RAX's own agent loop instead of Claude Code",
            "92.7% fewer tokens and 74.6% lower cost, mostly because the harness's fixed context is small (about " \
            "600 tokens against 18,000 to 20,000); the own loop was removed later (D-0024)",
            false),
    Run.new("g5p-mcp",
            "2026-12-19",
            "e984bd1796cb:experiments/g5p/results.md",
            "G5' through the MCP server: six multi-step tasks, three runs each, in Claude Code and Codex",
            "Claude Code 16.1% fewer tokens; Codex 58.6% more (25.6% more without the skill), as Codex already did " \
            "each task in one shell command",
            false),
    Run.new("G5'",
            "2026-12-19",
            "e984bd1796cb:experiments/g5p/results.md",
            "G5' through the shell entry `rax ruby` (D-0026), the same tasks",
            "holds in both: Codex 12.0% fewer tokens, Claude Code 32.4% fewer tokens and 33.3% less cost, with " \
            "equal success (18/18)",
            true),
    Run.new("g5p-code",
            "2026-12-20",
            "e984bd1796cb:experiments/g5p/results.md",
            "Does the guest's `Code` (Prism queries) save more on the same tasks?",
            "no gain: 69,661 input tokens a run against 64,732; the tasks were about text more than Ruby's " \
            "structure",
            true),
    Run.new("kb",
            "2026-12-20",
            "e984bd1796cb:experiments/kb/results.md",
            "Decisions as Ruby (.rax/decisions.rb) or as Markdown: what an agent spends to answer six questions",
            "the same cost: 0.638 USD for Markdown, 0.650 and, after the API was fixed, 0.654 for Ruby; for " \
            "finding a decision Ruby does not beat Markdown and grep, so the records and the design were not moved " \
            "then",
            true),
    Run.new("long-compaction",
            "2026-12-20",
            "e984bd1796cb:experiments/long/results.md",
            "Does an early compaction window, with or without RAX memory, make long work cheaper?",
            "no: 12.41 USD with early compaction and 5.91 with RAX memory, against 2.70 with Claude Code's defaults",
            false),
    Run.new("long-calls",
            "2026-12-21",
            "e984bd1796cb:experiments/long/results.md",
            "Does `rax setup claude` and its guide cut the model calls of long work (fewer-calls.md 4)?",
            "no difference shown: a mean of 2.62 USD against 2.41; the agent already folds its looks into few " \
            "commands",
            true),
    Run.new("long-replace",
            "2026-12-21",
            "e984bd1796cb:experiments/long/results.md",
            "Can a new session go on from the record's index instead of a compacted context (rax-memory.md 10)?",
            "no: all three runs failed, at 5.01, 5.73 and 6.80 USD, each new session reading the material again",
            false),
    Run.new("macos-probe",
            "2026-12-18",
            "e984bd1796cb:experiments/macos/RESULTS.md",
            "Does sandbox-exec contain a guest Ruby process on macOS 15 and 26?",
            "33 PASS and 1 FAIL on both: RLIMIT_CPU is not enforced, so CPU needs the host's watchdog; the OS " \
            "sandbox was later replaced by the box (D-0025)",
            false),
    Run.new("linux-probe",
            "2026-12-18",
            "e984bd1796cb:experiments/linux/RESULTS.md",
            "Does bubblewrap with seccomp contain a guest Ruby process on Linux?",
            "one FAIL in each run, `mountinfo host paths`: the guest learns host paths and the host name; the OS " \
            "sandbox was later replaced by the box (D-0025)",
            false),
    Run.new("box-probe",
            "2026-12-19",
            "e984bd1796cb:experiments/box-probe/probe-results.md",
            "Is a stock Ruby::Box (4.0.10) a security boundary?",
            "no: `Ruby::Box.main.eval` runs code in the main box, and heap, threads, ENV and the process are " \
            "shared; the patches of box/ close these (box/README.md)",
            true),
  ].freeze

  ENTRIES = [
    Entry.new("E1",
              "Hardened sandbox launch",
              "e984bd1796cb:docs/design/evidence.md:22",
              true,
              ""),
    Entry.new("E2",
              "Escape probes: hardened versus naive configuration",
              "e984bd1796cb:docs/design/evidence.md:44",
              true,
              ""),
    Entry.new("E3",
              "The fd 3/4 channel and protocol forgery",
              "e984bd1796cb:docs/design/evidence.md:84",
              true,
              ""),
    Entry.new("E4",
              "Persistence across turns",
              "e984bd1796cb:docs/design/evidence.md:99",
              true,
              "locals, methods and objects persisted across all 12 turns; a turn could call a tool mid-way and " \
              "continue; a denial surfaced as `ToolDenied` and a failing tool as `ToolError`; state changed before " \
              "an exception in a turn remained afterwards. A Binding created at top level exposed the driver's own " \
              "local variables to snippets; a Binding returned by a dedicated top-level method (`def " \
              "session_binding = binding`) did not. `Process.pid` was always 2 inside the pid namespace, and after " \
              "recovery as well."),
    Entry.new("E5",
              "Budgets, aborts and recovery",
              "e984bd1796cb:docs/design/evidence.md:110",
              true,
              ""),
    Entry.new("E6",
              "Divergence detection by replay",
              "e984bd1796cb:docs/design/evidence.md:133",
              true,
              ""),
    Entry.new("E7",
              "Overhead",
              "e984bd1796cb:docs/design/evidence.md:157",
              true,
              "plain process 8.26 ms; bwrap 55.16 ms; + seccomp 55.76 ms; + scope 70.17 ms (p95 78.90 ms); a " \
              "single hardened launch 78.0 ms. Turn latency median 0.02-0.03 ms. A tool round trip across the " \
              "sandbox 0.020-0.040 ms on the guest side; host-side tool handling, including two journal lines, " \
              "median 0.01 ms (no fsync)."),
    Entry.new("E8",
              "`Ruby::Box` is not a boundary",
              "e984bd1796cb:docs/design/evidence.md:165",
              false,
              "a monkey patch inside the box did not leak to the main box; but `Ruby::Box.main.eval` from inside " \
              "the box redefined the host's `Policy.allow?` from false to true; `ObjectSpace.each_object` from " \
              "inside the box found the host object and read the secret; `ENV` and the file system were reachable. " \
              "Same-VM code disabled a host `TracePoint` through " \
              "`ObjectSpace.each_object(TracePoint).each(&:disable)`."),
    Entry.new("E9",
              "TracePoint cost",
              "e984bd1796cb:docs/design/evidence.md:175",
              true,
              "`:call` x5.5-5.8, `:line` x9.2-9.6, `:c_call` x19-19.7. After `:c_call` had been enabled once and " \
              "disabled, the whole process stayed about 2.3 times slower (2.14 ms to 4.81 ms). Combined with E8, " \
              "in-guest TracePoint auditing is neither cheap nor tamper-proof."),
    Entry.new("E10",
              "Non-determinism and pins; the `String#hash` seed",
              "e984bd1796cb:docs/design/evidence.md:183",
              true,
              "levels 0, 1 and 2 each gave a different state hash in 3 of 3 runs (the `#hash`-dependent values " \
              "always differed); level 3 matched in 3 of 3. No way was found to set CRuby's per-process " \
              "`String#hash` seed from outside the process. `object_id` matched when allocation order matched. " \
              "Hash iteration order is insertion order and was not a source of divergence. v1 keeps level 1 only " \
              "(seed, seeded `Random.new`, `Time.now` as an effect) and adds `Process.clock_gettime`, " \
              "`SecureRandom` and `Random.urandom` as effects; that combination was not measured."),
    Entry.new("E11",
              "Effects by Fiber suspension",
              "e984bd1796cb:docs/design/evidence.md:197",
              false,
              "live then replay gave equal results with 0 real tool calls; 4 kinds of divergence fail-stopped. A " \
              "naive layer that always called `Fiber.yield` leaked the effect object as a plain value when the " \
              "effect happened inside `Enumerator#next` (the Enumerator's own Fiber received it; nothing was " \
              "journaled), and raised `FiberError` inside a `Thread`; internal iteration (`each`, `to_a`) and " \
              "`Enumerator::Lazy` were fine. Yielding only from the snippet's root Fiber and using a synchronous " \
              "handler elsewhere journaled all 4 patterns. One effect (proxy, `Data`, SHA-256, journal) cost 2.78 " \
              "us in process; a bare Fiber round trip 0.042 us. To the snippet an effect waiting for approval is " \
              "an ordinary method call."),
    Entry.new("E12",
              "Capability proxies",
              "e984bd1796cb:docs/design/evidence.md:209",
              true,
              "(spike) `repo.class` and `repo.nil?` were sent to the remote side and rejected; `==` fell back to " \
              "identity; a forged handle was rejected by the host; a snippet can enumerate proxies through " \
              "`ObjectSpace`. Cost per call: child process + pipe + JSON 9.40 us, `Ractor::Port` 8.16 us, local " \
              "call 0.08 us. (review) `to_s`, `hash`, `is_a?`, `tap` and `frozen?` failed with a misleading \"no " \
              "capability method\" error, and `PP.pp` printed the heap address."),
    Entry.new("E13",
              "Refinements as capabilities",
              "e984bd1796cb:docs/design/evidence.md:220",
              false,
              "inside the lexical scope the refined methods were visible through `send`, `method`, `&:sym` and " \
              "`instance_eval`; outside, every form raised `NoMethodError`. But a method defined with " \
              "`define_method` inside the scope carried the capability out, and `eval(\"using ...\")` re-enabled " \
              "it anywhere. Refined call 62.2 ns, plain call 69.9 ns (noise). Top-level `eval(\"using ...\")` and " \
              "top-level `using` in ISeq eval worked (review)."),
    Entry.new("E14",
              "World-view size",
              "e984bd1796cb:docs/design/evidence.md:229",
              false,
              "621 characters versus 735,038 (about 1:1184); built in 4.4 ms."),
    Entry.new("E15",
              "Code intake with Prism (for core-later S1)",
              "e984bd1796cb:docs/design/evidence.md:235",
              false,
              "10 / 50 / 100 / 200 lines took 0.160 / 0.772 / 1.511 / 3.152 ms (200 lines, 10 KB: parse alone 0.69 " \
              "ms). Static extraction missed `x = tools; x.read_file(\"a\")`. A name-based gate let `Kernel.eval` " \
              "and `Object.const_get(:ObjectSpace)` through. Without `scopes:` existing locals parse as method " \
              "calls. (review) `Prism.parse` of nested `[`: n = 7000 (14 KB) worked, n = 10000 (20 KB) raised " \
              "`SystemStackError`, which is not a `StandardError`. (review) A token normal form without newlines " \
              "made `foo\\nbar` and `foo bar` collide."),
    Entry.new("E16",
              "json and prism versions differ with `--disable-gems`",
              "e984bd1796cb:docs/design/evidence.md:246",
              true,
              "with RubyGems, prism 1.9.0 and json 2.21.2 (installed gems); with `--disable-gems`, prism 1.8.1 and " \
              "json 2.18.0 (the default gems of the standard library). Hence the epoch bundle with vendored gems " \
              "and an explicit `-I`."),
    Entry.new("E17",
              "JSON parser edge cases",
              "e984bd1796cb:docs/design/evidence.md:255",
              true,
              "`JSON.parse(\"[1e400]\")` returned `[Infinity]` without raising; duplicate object keys silently " \
              "kept the last value; a lone surrogate raised `ParserError`."),
    Entry.new("E18",
              "Sandbox review findings",
              "e984bd1796cb:docs/design/evidence.md:262",
              true,
              ""),
    Entry.new("E19",
              "Guest runtime facts under `--disable-gems`",
              "e984bd1796cb:docs/design/evidence.md:277",
              true,
              "`DidYouMean`, `ErrorHighlight` and `SyntaxSuggest` were undefined until required; an explicit " \
              "`require \"did_you_mean\"` restored suggestions. Code run through `binding.eval` got no " \
              "error_highlight location even with `RubyVM.keep_script_lines = true`. `Time.parse` raised " \
              "`NoMethodError` without `require \"time\"`. Methods defined by a top-level `def` were visible " \
              "inside another module's singleton methods; singleton methods of `main` were not. `Fiber.new { " \
              "eval(\"Fiber.yield 123\") }.resume` returned 123: a snippet's `Fiber.yield` reaches whoever resumed " \
              "it."),
    Entry.new("E20",
              "Ruby API behaviour used by the guest",
              "e984bd1796cb:docs/design/evidence.md:287",
              true,
              "inside `Thread.handle_interrupt(RuntimeError => :never) { ... }` a `Thread#raise` is deferred until " \
              "the block ends. `GC.stat(:total_allocated_objects)` and `GC.stat(:time)` are monotonic, while " \
              "`ObjectSpace.count_objects` decreases after GC. A minimal hand-written `Fiber::Scheduler` crashed " \
              "with `SystemStackError` (believed to be a bug in that scheduler, not in Ruby). `Fiber::Scheduler` " \
              "does not intercept `Time.now` or `rand`. `Marshal.dump` refuses values such as `Proc` and `IO`."),
    Entry.new("E21",
              "ruby.wasm and wasm hosts",
              "e984bd1796cb:docs/design/evidence.md:297",
              true,
              "under Node, `system(\"id\")` and `system(\"exit 3\")` both returned `true` with exit status 0 " \
              "without starting anything (only `fd_fdstat_get` was called); a 1 GiB string grew linear memory from " \
              "320 to 1344 MiB and host RSS to 1511 MiB, which never shrank; Node gave no memory limit and no " \
              "fuel; the default JS bridge is a full escape to the host; clocks and randomness could be pinned " \
              "through imports, and even `String#hash` matched across runs. Under wasmtime, fuel gave " \
              "deterministic cutoffs, but an instance could not be reused after a fuel trap, and the distributed " \
              "wasip1 build had no slot for custom host imports. wasmtime-rb 50.0.0 pins wasmtime 50.0.0, which " \
              "lacks the fixes for two critical and two high advisories published on 2026-12-04 (fixed in 50.0.4 " \
              "and 51.0.1)."),
    Entry.new("E22",
              "Loading skill code (for core-later S10 and S14)",
              "e984bd1796cb:docs/design/evidence.md:309",
              true,
              "`Module#set_temporary_name` on a named module (`Skills::FetchIssue`) raised `RuntimeError: can't " \
              "change permanent name`. Code run through `RubyVM::InstructionSequence` eval " \
              "(`load_from_binary(bin).eval`) did not appear in `$LOADED_FEATURES` (it stayed an empty array), so " \
              "a later `require` of the same file would define it a second time. Top-level `using` worked under " \
              "ISeq eval (also in E13)."),
    Entry.new("E23",
              "`Timeout` inside the VM",
              "e984bd1796cb:docs/design/evidence.md:318",
              true,
              "on the loop, `Timeout::Error` came after 102.3 ms and 101.9 ms (two runs), about twice the 50 ms " \
              "asked. The C operation, which took 16,349.9 ms without `Timeout`, was interrupted after 245.1 ms " \
              "and 314.7 ms (two runs). The wrapper's own overhead was within noise (x0.99). Whether other C " \
              "functions check for interrupts was not tested. An in-guest cutoff therefore lands at a " \
              "timing-dependent point."),
    Entry.new("E24",
              "Ractor is not a security boundary (Ruby 4.0.7)",
              "e984bd1796cb:docs/design/evidence.md:328",
              false,
              "blocked: constants referring to main's unshareable objects (`Ractor::IsolationError`), " \
              "`Ractor.main[:k]`, `ObjectSpace._id2ref`, `ObjectSpace.each_object` (it saw none of main's " \
              "objects), `Fiddle.dlopen` (`Ractor::UnsafeError`). Not blocked: `eval(\"def Policy.allow?(_) = " \
              "true\")` changed main's decision; `Kernel.prepend` applied to every Ractor; `ENV` writes were " \
              "visible to main; `File` reads and writes, backticks and `spawn`, `Process.kill` and, with " \
              "`RUBY_BOX=1`, `Ruby::Box.main.eval` worked; reading `/proc/self/mem` recovered the secret only main " \
              "held. Ruby 4.1's class-ownership rule (#22226) is expected to stop the method rewrite only."),
    Entry.new("E25",
              "`error_highlight` and eval'd code",
              "e984bd1796cb:docs/design/evidence.md:342",
              false,
              "no caret or code excerpt in any form; code loaded from a file showed them. The failing call node " \
              "could still be found with `RubyVM::AbstractSyntaxTree.node_id_for_backtrace_location` and Prism's " \
              "`node_id`."),
    Entry.new("E26",
              "A hand-written Fiber scheduler aborted the VM",
              "e984bd1796cb:docs/design/evidence.md:350",
              false,
              "the VM aborted with `[BUG] pthread_mutex_lock: Invalid argument` in 3 runs of 3. The cause was not " \
              "found. Separately, a `blocking_operation_wait` hook that called the work inside a non-blocking " \
              "Fiber recursed into `SystemStackError`; wrapping it in `Fiber.blocking` fixed that."),
    Entry.new("E27",
              "Prism diagnostics and an allowlist check",
              "e984bd1796cb:docs/design/evidence.md:359",
              false,
              "errors come as structured records with messages such as \"expected an expression after `=`\" and " \
              "locations. The check rejected `ConstantReadNode`, `XStringNode`, `DefNode` (in that experiment) and " \
              "calls to `eval`; 200 lines took 0.78 ms. `DidYouMean::SpellChecker.new(dictionary: %w[list read " \
              "write]).correct(\"lst\")` gave `[\"list\"]`. `Regexp.timeout=` and `Regexp.linear_time?` exist on " \
              "4.0.10."),
    Entry.new("E28",
              "Worst cases of the RAX Script budgets (Ruby 4.0.10)",
              "e984bd1796cb:docs/design/evidence.md:369",
              false,
              "every case stopped with `BudgetExceeded` at its cap. Wall time and RSS growth per case: ``` case " \
              "status steps ms RSS +MB stopped by steps: empty loop budget 1000001 517.4 0.0 step budget of " \
              "1000000 exceeded (BudgetExceeded) steps: arithmetic loop budget 1000001 312.8 0.3 step budget of " \
              "1000000 exceeded (BudgetExceeded) steps: block iteration budget 1000001 341.5 0.1 step budget of " \
              "1000000 exceeded (BudgetExceeded) steps: nested iterators budget 1000001 452.4 0.0 step budget of " \
              "1000000 exceeded (BudgetExceeded) int bits: squaring budget 96 0.2 0.0 an Integer result of bits of " \
              "12986 beyond the limit of 8192 (BudgetExc int bits: power budget 28 0.1 0.0 an Integer result of " \
              "bits of 9510 beyond the limit of 8192 (BudgetExce string bytes: doubling budget 65686 0.7 1.0 a " \
              "String of bytes of 2097152 beyond the limit of 1048576 (BudgetExceed alloc: copies of a big string " \
              "budget 1000585 0.8 0.9 step budget of 1000000 exceeded (BudgetExceeded) alloc: arrays budget 2188 " \
              "32.6 61.6 allocated bytes of 67207064 beyond the limit of 67108864 (BudgetExceed collection: push " \
              "loop budget 600011 206.9 0.6 a collection of length of 100001 beyond the limit of 100000 (BudgetExc " \
              "value nodes: shared nesting compare budget 414 119.8 0.9 a value of more than 1000000 elements " \
              "(counting shared ones each time) value nodes: sort of nested budget 10016 30.5 0.2 a value of more " \
              "than 1000000 elements (counting shared ones each time) format: wide budget 677 19.1 26.7 allocated " \
              "bytes of 67502992 beyond the limit of 67108864 (BudgetExceed regexp: scan big string budget 15640 " \
              "0.2 0.0 an Array of length of 1000000 beyond the limit of 100000 (BudgetExceed gsub: big " \
              "replacement budget 2713 31.0 37.0 allocated bytes of 67502552 beyond the limit of 67108864 " \
              "(BudgetExceed inspect: big nested value budget 281 308.5 45.1 allocated bytes of 67277595 beyond " \
              "the limit of 67108864 (BudgetExceed join: big budget 136421 19.0 0.2 allocated bytes of 68078147 " \
              "beyond the limit of 67108864 (BudgetExceed sort_by: big budget 1700015 0.9 0.0 step budget of " \
              "1000000 exceeded (BudgetExceeded) ``` The slowest took 0.5 s here and 1.2 s in the first run " \
              "(step-bound loops); the largest memory growth was about 62 MB (the allocated-bytes cap). One " \
              "machine, two runs; no variance statistics."),
    Entry.new("E29",
              "How deep RAX Script can recurse inside a Fiber (Ruby 4.0.10)",
              "e984bd1796cb:docs/design/evidence.md:402",
              false,
              ""),
    Entry.new("E30",
              "S9: RAX against JSON tool calling on a local model",
              "e984bd1796cb:docs/design/evidence.md:414",
              false,
              ""),
  ].freeze

  PROBES = [
    Probe.new("X1",
              "error_highlight on eval'd snippets",
              "e984bd1796cb:docs/research/cruby-harness-features.md:23"),
    Probe.new("X2",
              "Marshal round trip of working-note values",
              "e984bd1796cb:docs/research/cruby-harness-features.md:24"),
    Probe.new("X3",
              "object_id, `String#hash`, inspect address across two processes",
              "e984bd1796cb:docs/research/cruby-harness-features.md:25"),
    Probe.new("X4",
              "session Binding semantics (where defs, constants, ivars land)",
              "e984bd1796cb:docs/research/cruby-harness-features.md:26"),
    Probe.new("X5",
              "re-execution of N turns vs Marshal snapshot",
              "e984bd1796cb:docs/research/cruby-harness-features.md:27"),
    Probe.new("X6",
              "fork as an in-process checkpoint",
              "e984bd1796cb:docs/research/cruby-harness-features.md:28"),
    Probe.new("X7",
              "observing a turn: Prism, hooks, diffs, ObjectSpace, GC",
              "e984bd1796cb:docs/research/cruby-harness-features.md:29"),
    Probe.new("X8",
              "YJIT / ZJIT on data crunching and on method-heavy code",
              "e984bd1796cb:docs/research/cruby-harness-features.md:30"),
    Probe.new("X9",
              "guest boot time variants",
              "e984bd1796cb:docs/research/cruby-harness-features.md:31"),
    Probe.new("X10",
              "ISeq binary cache through `load_iseq`",
              "e984bd1796cb:docs/research/cruby-harness-features.md:32"),
    Probe.new("X11",
              "`Ruby::Box` as a hygiene namespace",
              "e984bd1796cb:docs/research/cruby-harness-features.md:33"),
    Probe.new("X12",
              "Ractor / Thread parallel speedup, Ractor constraints",
              "e984bd1796cb:docs/research/cruby-harness-features.md:34"),
    Probe.new("X13",
              "synchronous pipe RPC for capabilities (JSON vs Marshal)",
              "e984bd1796cb:docs/research/cruby-harness-features.md:35"),
    Probe.new("X14",
              "standard library availability with and without RubyGems",
              "e984bd1796cb:docs/research/cruby-harness-features.md:36"),
    Probe.new("X15",
              "bundled gems under `--disable-gems` via `-I`",
              "e984bd1796cb:docs/research/cruby-harness-features.md:37"),
    Probe.new("X16",
              "determinism pins by `prepend`",
              "e984bd1796cb:docs/research/cruby-harness-features.md:38"),
    Probe.new("X17",
              "presence of misc APIs (`Process.warmup`, `GC.config`, `Warning.categories`, " \
              "`instance_variables_to_inspect`)",
              "e984bd1796cb:docs/research/cruby-harness-features.md:39"),
  ].freeze

  CITE = /\[measured:? ([^\]]+)\]|^\|.*\|\s*((?:[EX]\d+|G5')(?:, (?:[EX]\d+|G5'))*)\s*\|\s*$/

  class << self
    def runs = RUNS
    def entries = ENTRIES
    def probes = PROBES
    def all = RUNS + ENTRIES + PROBES
    def [](id) = all.find { _1.id == id } || raise(KeyError, "no evidence #{id}")
    def search(pattern) = all.select { |e| e.to_h.values.join(" ").match?(pattern) }

    def list(items = all)
      puts items
      nil
    end

    # Prints what it checked and each problem.
    def check(root = Dir.pwd)
      problems = cited_missing(root)
      problems += all.map(&:id).tally.select { _2 > 1 }.keys.map { "#{_1}: two items with this id" }
      puts "checked the citations of the current docs against #{RUNS.size} runs, #{ENTRIES.size} entries and " \
           "#{PROBES.size} probes: #{problems.empty? ? 'no problems' : "#{problems.size} problems"}"
      puts problems
      nil
    end

    private

    # Ids of evidence the current docs cite, in [measured: ...] or in the last column of a table, that do not exist.
    def cited_missing(root)
      known = all.map(&:id)
      docs = defined?(::Design) ? ::Design::CURRENT_DOCS : %w[README.md AGENTS.md docs/design/rws-design.md]
      docs.flat_map do |doc|
        path = File.join(root, doc)
        next [] unless File.file?(path)

        File.read(path).each_line.with_index(1).flat_map do |line, n|
          line.scan(CITE).flatten.compact.flat_map { _1.scan(/\b[EX]\d+\b|G5'/) }.uniq
                .reject { known.include?(_1) || _1 == "En" || _1 == "Xn" }.map { "#{doc}:#{n} cites #{_1}, " \
                "which is no evidence" }
        end
      end
    end
  end
end
