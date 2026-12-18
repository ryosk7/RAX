# RAX (Ruby Agent Execution): design

RAX is an LLM agent harness that runs inside Ruby. A Ruby program owns the agent loop; the LLM is a function that
program calls. The LLM acts by writing Ruby, which RAX parses with Prism and runs, without `eval`, as an allowlisted
subset in its own interpreter. Every effect, the LLM call included, goes through one Fiber-based effect handler that
authorizes, journals and replays it.

This document replaces the design of D-0002 to D-0006 (a provider client in a trusted core and the LLM's code in a
sandboxed native CRuby guest). It follows D-0007, D-0008 and D-0009. Measured facts it relies on are in
`docs/design/evidence.md` (E-numbers); the literature behind it is summarized in section 15.

## 0. Decisions and evidence legend

### 0.1 Binding decisions (the files in `docs/decisions/` are authoritative)

| Decision | What it fixes here |
|---|---|
| D-0007 | No LLM provider API keys. |
| D-0008 | Ruby 4.0.10. The Ruby program owns the loop; the LLM is an effect (`llm.invoke`). LLM-written Ruby is never `eval`ed: Prism parses it and RAX interprets an allowlisted subset in the harness process. |
| D-0009 | v1 builds the model interface (scripted and replay models in tests; a local model behind an OpenAI-compatible server first). One user. Replay gives recovery and audit from interpreter snapshots plus the journal. Value is measured by cost (tokens), then safety and observability. |

### 0.2 Evidence legend

- [measured: En] a result in `docs/design/evidence.md`.
- [docs: ...] a primary source (Ruby documentation, NEWS, a paper).
- [inference] a design judgement; it becomes a test or a measurement in the plan (section 13).
- [unverified] needed by the design, not yet run.

## 1. Goals and non-goals

### 1.1 Goals

| # | Goal | Checked by |
|---|---|---|
| G1 | The LLM acts by writing Ruby that RAX interprets in a persistent session: local variables and methods it defines survive across turns. | S4-S7 |
| G2 | The LLM's code reaches nothing but the values and capabilities the interpreter hands it. Every external effect is authorized by policy and journaled before it runs. | S3, S6, S11, the escape corpus |
| G3 | Killing the process loses no committed turn. Recovery restores the session from a snapshot and the journal and repeats no external effect; an effect whose outcome is unknown goes to the person. | S10 |
| G4 | Runaway code stops at deterministic budgets (interpreter steps, value sizes) and the session at token, turn and time budgets. | S4, S5, S12 |
| G5 | The model is swappable: the loop talks to one model interface; a new model needs only an adapter; no provider API key. | S8 |
| G6 | **The central claim, measured:** on the same model and tools, a task costs fewer tokens through RAX's Ruby than through ordinary JSON tool calling, at no worse success rate. | S9, S12 |

### 1.2 Non-goals

- Running arbitrary Ruby, gems or C extensions written by the LLM. The LLM's language is a subset (section 5).
- Being a sandbox for untrusted programs in general.
- Multi-tenancy, several users, a daemon (D-0009).
- Fork and rewind of sessions (D-0009); cloud LLM providers reached with API keys (D-0007).
- In-VM isolation of untrusted Ruby: measured not to exist (section 9.1).

### 1.3 Where the harness functions live

| Harness function | Where in RAX | Ruby feature doing the work |
|---|---|---|
| Agent loop | `Rax::Loop`, plain Ruby the person can read and replace | ordinary Ruby; runs in a task Fiber |
| The action language | RAX Script: Ruby syntax, a subset | Prism parses it; Ruby's own semantics for the allowed core methods |
| Suspension at effects and approvals | `Rax.perform(effect)` | `Fiber.yield` / `resume` (no coloured functions) [measured: E11] |
| Capabilities | values of the interpreter, bound to tool manifests | method-call syntax; `Data` for requests |
| Session state | the interpreter's environment, plain data | `Hash` (insertion order), frozen copies |
| Diagnostics for the LLM | interpreter errors in Ruby's own wording | Prism's syntax errors, `DidYouMean::SpellChecker` |
| Determinism | no clock or entropy except through effects | the interpreter simply has no other way to reach them |
| Concurrency of effects | `concurrently { ... }` | child Fibers, a deterministic batch order |
| Recording and replay | the effect handler and the journal | `Data` records, `Rax::CanonicalJSON` |

## 2. Glossary

- **Harness process**: the one Ruby process that runs the loop, the interpreter, the effect handler and the adapters.
- **RAX Script**: the subset of Ruby the LLM writes (section 5).
- **Snippet**: one block of RAX Script the LLM produced in one turn.
- **Turn**: interpreting one snippet against the session, from `turn_begin` to `turn_commit` or `abort`.
- **Session**: the conversation plus the interpreter environment, kept across turns.
- **Effect**: a request that leaves the interpreter: a tool call, `llm.invoke`, the clock, entropy, an approval.
- **Capability**: a value in the interpreter that names a granted tool resource (`notes`, `repo`); calling a method on
  it performs an effect.
- **Adapter**: trusted Ruby code that executes one tool's effects.
- **Snapshot**: the canonical encoding of the interpreter environment after a committed turn.

## 3. Architecture

### 3.1 Components

```
+-- harness process (Ruby 4.0.10, one session, one user) -----------------------------+
|                                                                                       |
|  Rax::Loop (task Fiber)                                                               |
|    builds the context -> perform(llm.invoke) -> extracts the snippet                  |
|    -> Rax::Script.run(snippet, env) -> renders the observation -> next step           |
|                                                                                       |
|  Rax::Script (interpreter)  -- LLM-written code lives only here -- trust boundary --   |
|    Prism parse -> allowlisted nodes -> tree walk over RAX values -> perform(effect)   |
|                                                                                       |
|  Rax::Effects (handler, resumes the task Fiber)                                       |
|    validate -> canonicalize -> policy -> approval prompt -> journal -> adapter        |
|    replay mode: recorded results, request check                                       |
|                                                                                       |
|  adapters: model (scripted | replay | OpenAI-compatible local)  tools  clock  random   |
|  journal (JSONL, checksums, anchor)   blob store   snapshots   vault (keys, creds)    |
+---------------------------------------------------------------------------------------+
```

### 3.2 Trust boundaries

| Boundary | Trusted | Untrusted | What crosses |
|---|---|---|---|
| B1 the interpreter | loop, handler, adapters, journal, vault | the snippet and every value it computes | RAX values (section 5.2) and `Rax::Effect` requests |
| B2 the outside world | the harness | model output, tool responses, documents | canonical requests out; responses in as data |
| B3 the person | the approver at the terminal | - | sanitized terminal output and decisions bound to requests |

B1 is a language boundary RAX implements, not a VM boundary: the snippet never becomes Ruby code the VM runs. What
can break it is listed in section 9.

### 3.3 One step of the loop

1. The loop builds the model request from the session (section 6.3) and performs `llm.invoke`. The handler journals
   `model_request`, calls the model adapter, journals `model_response`, and resumes the loop with the response.
2. The loop extracts the snippet (section 6.2). No snippet: the response is a message to the person; the loop waits
   for the person's reply.
3. The loop journals `turn_begin` (code digest, code blob) and runs `Rax::Script` on the snippet against the session
   environment, inside the task Fiber.
4. Each capability call, `clock.now` or `random` in the snippet performs an effect: the handler validates it,
   decides by policy, asks the person if needed, journals intent and result around the adapter, and resumes the
   interpreter with the result.
5. The snippet ends, raises, or hits a budget. The interpreter returns the outcome, the captured output and the new
   environment. The loop journals `turn_end` and `turn_commit` with the snapshot of the environment, or `abort`
   (the environment is discarded and the previous snapshot stays current).
6. The loop renders the observation from journaled values and appends it to the conversation.

## 4. Effects: the trusted centre

### 4.1 Types

```ruby
module Rax
  Effect       = Data.define(:target, :method, :args)
  #   target: "tool:notes" | "clock" | "random" | ...; args: an Array of RAX values (keywords as a trailing Hash)
  EffectResult = Data.define(:status, :value, :error, :source)
  #   status: :ok | :denied | :error;  source: :live | :journal (replay)
end
```

The canonical form of an effect is `Rax::EffectRequest` (built in S1) with `cap_kind` and `resource_id` set to the
target and `args` set to `{"args" => <value encoding of the arguments>}` (5.7); `payload_mac` and `idem_key` come from
`Rax::Keyed` (section 7.4). The model call (`llm.invoke`) is an effect of its own class with its own records
(`model_request`, `model_response`); it is built with the loop in S8.

### 4.2 `perform`

`Rax.perform(effect)` is `Fiber.yield` from the task Fiber; the handler, outside it, resumes the Fiber with the
result. The task Fiber is marked in a fiber-local variable, which child Fibers do not inherit, so `perform` from any
other Fiber raises `Rax::NotInTask` (4.5). Code above `perform` (the loop, the interpreter) sees an ordinary method call that returns a value or
raises. A `:denied` result raises `Rax::Denied` inside the snippet, which the snippet can rescue; `:error` raises
`Rax::EffectError`. The handler is the only code that writes the journal and the only code that calls adapters.

There is no `Fiber::Scheduler` in v1: RAX code does not do blocking I/O inside the task Fiber, and a hand-written
scheduler brought a VM abort on `Thread#join` [measured: E26] (section 9.3).

### 4.3 The handler pipeline

For each effect, in this order:

1. **Validate**: the target exists and is granted; the method is in the manifest; the arguments are RAX values
   (section 5.2) and match its schema. Failure: `:error` without journaling an intent. A manifest entry
   (`Effects::MethodSpec`) gives the effect class, the parameters (`Effects::Param`: name, type from a fixed set
   `string integer float number boolean symbol array hash any`, required or not, positional or keyword) or only an
   arity, and one line of documentation; `help` prints it as `notes.write(text (String), tag: String?) -> outward`.
   The schema message names the parameter, never the value.
2. **Canonicalize**: `EffectRequest`, `payload_mac`, `idem_key` (from the logical turn and the effect's sequence
   number in the turn).
3. **Replay check**: in replay mode the journal holds a request at this position; it must have the same
   `payload_mac`, or the session fail-stops (divergence, section 7.6). The recorded result is returned
   (`source: :journal`).
4. **Policy** (section 8): `:deny` -> `:denied`; `:ask` -> the approval prompt; `:allow` -> continue.
5. **Journal** `effect_intent`, **run the adapter**, **journal** `effect_result`, resume. Which of these records are
   durable is fixed by the effect class (4.4) and nowhere else. The adapter receives a frozen deep copy of the
   arguments; its result must be a RAX value and the task receives a fresh copy of it (an outward adapter that
   returns anything else did act, so its outcome is `unknown` as below). An adapter raises
   `Rax::AdapterError` when the effect certainly did not happen (`:error`, its message shown); any other exception
   is shown by class only (its message may carry secrets) and, for an outward effect, makes the outcome unknown: the
   result is journaled as `unknown`, `needs_attention` is made durable and the handler raises `Rax::NeedsAttention`
   outside the task. Adapters bound their own time (the HTTP transport has open and read timeouts); the handler
   imposes none, because cutting a thread at a timing-dependent point is not reliable [measured: E23].

### 4.4 Effect classes

| Class | Examples | `effect_intent` | `effect_result` | On recovery without a result |
|---|---|---|---|---|
| `recorded` | `clock.now`, `random` | none | not durable (made durable by `turn_commit`) | the turn is uncommitted; it is aborted |
| `read` | `notes.list`, `repo.get` | not durable | not durable (made durable by `turn_commit`) | the turn is aborted; nothing outside changed |
| `outward` | `chat.post`, `notes.write` | **durable** before the adapter | **durable** before the interpreter resumes | **unknown**: `needs_attention`; never re-run automatically |
| `llm` | `llm.invoke` | `model_request`, durable | `model_response`, durable | resent; the possible double cost is recorded |

This table is the only statement of effect-record durability; section 7.2 refers to it.

Adapters that accept an idempotency key receive `idem_key`, so a resend after a crash is deduplicated by the remote
side where it can be. "Exactly once" is not claimed [docs: Agent libOS, arXiv 2606.03895; ACRFence, arXiv
2603.20625].

### 4.5 Concurrency

`concurrently { [a.get(1), b.get(2)] }` evaluates each element of the block's final array literal in its own child
Fiber of the interpreter. A child that reaches an effect yields to the interpreter's turn driver, never to the
handler; when every child is waiting or done, the driver performs **one** batch effect from the task Fiber, so
`perform` is only ever called from the task Fiber. The handler runs the batch's adapters on helper threads, journals
results in batch order (by the child's position), and the driver resumes the children in that order. The order of
journal records therefore never depends on timing. This rule exists because a `Fiber.yield` from a nested Fiber
reaches whoever resumed that Fiber, which let an effect bypass journaling in the old design [measured: E11]; S6 tests
an effect inside a nested child.

A batch goes through the pipeline of 4.3 in two halves: every effect is validated, decided (approvals are asked one
at a time, in order) and its intent journaled before any adapter runs; then the adapters run on threads, and the
results are journaled in position order once all have returned. If an outward effect of the batch has an unknown
outcome, the other results are journaled first and `Rax::NeedsAttention` is raised after them. A test runs the same
batch under random adapter latencies and compares the journals.

## 5. RAX Script: the LLM's language

### 5.1 Principle

The snippet is parsed by Prism and evaluated node by node by `Rax::Script`, a tree-walking interpreter written in
Ruby. **Deny by default**: a node type, a method or a constant not in the tables of this section is a
`Rax::Script::Unsupported` error with a message naming what is supported instead. Nothing from the snippet is ever
passed to `eval`, `instance_eval`, `send`, `public_send`, `define_method`, `const_get` or any method that takes a
name or code. CaMeL evaluates Python ASTs the same way [docs: CaMeL]; checking a snippet against an allowlist and then
`eval`ing it would give no safety, since name-based gates let `Kernel.eval` and `Object.const_get` through
[measured: E15]. Checking nodes against an allowlist is cheap [measured: E27].

### 5.2 Values

A RAX value is one of:

| Value | Ruby representation | Notes |
|---|---|---|
| nil, true, false | the same | |
| Integer | `Integer` | bit length capped (`max_int_bits`) |
| Float | `Float` | non-finite results allowed, encoded tagged in snapshots |
| String | `String`, UTF-8, valid | byte size capped (`max_string_bytes`) |
| Symbol | `Symbol` | from literals and hash-key syntax only; no `to_sym` (unbounded symbol creation) |
| Array, Hash | `Array`, `Hash` (keys: RAX values) | element count capped; mutation allowed; aliasing kept |
| Range | `Range` of Integer | |
| Capability | `Rax::Script::Cap` (frozen; its name and effect target, both Strings) | method calls perform effects; not a Hash key, not an effect argument |
| Function | `Rax::Script::Func` (name, signature, source of its `def`) | defined by `def`; held in the environment's functions, not a value a snippet can hold |
| Error | `Rax::Script::ErrorValue` (class name, message), frozen | bound by `rescue => e`; `message`, `inspect`, `to_s` |
| Regexp | `Regexp`, frozen, compiled once per literal | from literals only (5.4) |

Rules that keep live and restored state identical (5.7) and keep Ruby callbacks out:

- **Hash keys are scalars**: nil, true, false, Integer, Float, String, Symbol. An Array or Hash as a key is
  `Unsupported` (a mutated key changes lookups live but not after a snapshot round trip).
- **Frozen Strings are state**: Ruby freezes String Hash keys (and `Hash#keys` returns those frozen Strings), so a
  snippet can hold frozen Strings; `k << "x"` on one raises `FrozenError` as in Ruby. Snapshots keep them frozen
  (5.7), so a restored environment behaves as the live one. (Unfreezing every native result instead would need a walk
  of every result that can carry a key.) A frozen String's identity cannot be observed in RAX Script (there is no
  `equal?` or `object_id`, and it cannot change), and Ruby interns String keys, so two Hashes' equal keys are often
  one object; snapshots therefore store frozen Strings as values and restore them interned (`-text`), which keeps a
  live session and a restored one byte-identical.
- **Comparing and hashing are weighed**: before a method that compares, hashes or flattens elements (`==`, `<=>`,
  `include?`, `uniq`, `sort`, `tally`, `-`, `&`, `flatten`, block results of `sort_by`/`group_by`, ...) the
  interpreter counts the values involved as a tree, a shared value counting each time it is reached, and their
  nesting. Over `max_value_nodes` elements or `max_value_depth` levels the turn ends with `BudgetExceeded`; the count
  is charged as steps. Without it a value that holds the same Array twice at each of 40 levels makes `a == b` take
  2^40 comparisons in C after a few hundred steps, and deep nesting makes C recursion overflow the stack at a depth
  that depends on the caller's stack (found in review of S4, kept as tests). RAX's own recursive code (inspect,
  `to_s`, `join`, the value encoding) stops at the same depth; `SystemStackError` in a core method remains a
  backstop that also ends the turn.
- **Hash lookups with a key that cannot be a key** (an Array, a Hash) miss at once: `h[a]` is nil, `key?` false,
  `fetch` raises `KeyError` with a bounded inspect of the key. Ruby would hash the key and print all of it into the
  error message.
- **Capabilities and functions are opaque**: `Cap` holds the capability's name and its effect target, never an
  object, so there is nothing behind it to reach; the snippet gets one by writing a granted name (`notes`), and the
  tools of the turn decide what its methods do. `Func` holds its name, parameters and source. Both define
  `to_s`/`inspect` (`#<Cap notes>`, `#<Func helper/2>`) and `==` by content, and no `<=>`; no address or adapter
  object can be printed. A `Cap` is not a RAX value for effects (an adapter never receives one).
- The interpreter checks after every native call that the result is a RAX value obeying these rules; anything else
  is an internal error that aborts the turn (fail closed). Values given to adapters are deep-copied and frozen
  (`Ractor.make_shareable` on the copy), so a tool sees exactly what was authorized [inference].

### 5.3 Nodes (v1)

Allowed: literals (integer, float, string with interpolation, symbol, array, hash, range, regexp literal without
interpolation), local variable read and write, multiple assignment, operator assignment (`+=`, `||=`, `&&=`),
`if`/`unless`/ternary/`case`-`when` on values, `while`/`until`, `and`/`or`/`not`, `return`/`next`/`break`,
`begin`/`rescue`/`ensure` (rescuing RAX error classes by name), `raise` with a message, method calls (5.4), blocks
passed to the iterators of 5.4, `def` with positional and keyword parameters (no blocks, no `yield`), string
formatting with `format`.

A `def` (required and optional positional parameters, required and optional keywords; no receiver, rest, block
parameter or `def` inside it) defines a function in the environment and returns its name as a Symbol, as in Ruby.
A call runs in a fresh scope that sees only its parameters; `return` leaves it; keywords are taken only from
`key: value` arguments, as in Ruby 3. Names of built-in functions and granted capabilities cannot be defined. The
function keeps the source of its `def`, which is parsed and checked again (once per turn) when it is called, so a
function restored from a snapshot can do nothing the parser would refuse.

Denied in v1 (each with a message): constants other than the allowed names, class and module definitions, instance,
class and global variables, `self` other than as an implicit receiver, backticks and `%x`, `eval` and every
reflective method, lambdas and procs, `yield`, `BEGIN`/`END`, `__method__`-style keywords, `require`, `ObjectSpace`,
`Fiber`, `Thread`, `Ractor`, `IO` and `File`. A later step may admit more after S9 measures how often the LLM writes
outside the subset.

### 5.4 Methods

- **Core values**: per exact class (`instance_of?`, so no subclass sneaks in), a table of allowed methods as
  `UnboundMethod`s taken from the core class once at load time and called with `bind_call`; a snippet's method name is
  only a key into this table and never reaches `send` or `public_send`. Every entry declares its arity, whether it
  takes a block, a cost charged as steps by receiver size (constant, linear, n log n), and, when its result can
  outgrow its inputs, an **output-size bound** checked before the call: `String#*`/`+`/`<<`/`center`/`gsub` (with
  the replacement's back-references), `Array#*`/`+`/`product`/`[]=`, `Integer#*`/`**`/`<<`/`pow`, `Range#to_a`,
  `Hash#merge`, `format`/`String#%`. Bounds run inside the same error mapping as the call, so a bound that fails
  in Ruby (`(..5).to_a`) is a RAX error, never a host exception. The tables exclude every method that takes a name
  or code, returns an object outside 5.2, or loops in C without a block over a Range that may be huge or endless
  (`Range#count`, `sum`, `any?` and others are written in the interpreter or need a block).
- **Methods written in the interpreter**, because Ruby's form is unsafe or unbounded: `inject`/`reduce` (with a
  Symbol the method is looked up in the tables, never sent by name), `sum` (Ruby's own sum for numbers, so Float
  compensation matches; `+` through the tables otherwise), `count`, `join`, `flatten` (leaves counted first),
  `Array#*` with a String, `format`/`sprintf`/`String#%` (directives `%s %d %i %x %X %o %b %B %f %e %E %g %G %%` with
  flags, width and precision; `%s` arguments rendered by RAX; `%p`, `*` and positional directives not offered),
  `Integer()` and `Float()` (digits bounded), and `match`.
- **Blocks**: `{ |a, (b, c)| ... }` with plain parameters and groups, and `&:name`. The Ruby block a core method
  receives only runs the RAX block: its arguments are checked as RAX values, its parameters follow Ruby's proc rules,
  variables first assigned in it do not outlive it, `next` and `break` work as in Ruby, and every step inside it is
  counted (it may perform effects). Results a method compares or hashes are weighed; results `gsub` turns into text
  are rendered by RAX. Without a block, `each_with_index` and `each_slice` return an Array of what they would yield
  (Ruby returns an Enumerator, which is not a RAX value), after a size check.
- **Deviations from Ruby** (checked against Ruby on a generated corpus, S5): counts, widths and indexes must be
  Integers (Ruby also takes Floats); `match` returns a Hash (`0` the whole match, `1..` the groups, Symbols for named
  groups); `format` with more arguments than directives raises (Ruby ignores the rest unless `$DEBUG`); results
  Ruby gives as Rational or Complex (`2 ** -1`, `(-8) ** 0.5`) are errors.
- **Regexp**: literals only, without interpolation and with flags `i`, `m`, `x`, and only those for which
  `Regexp.linear_time?` is true (others are `Unsupported`, with the reason), so matching time depends on input size
  alone and the step budget can charge it; `match?`, `=~`, `match`, `scan`, `split`, `sub`, `gsub`, `case`/`when`.
  A `Regexp.new(source, options, timeout:)` timeout stays as a backstop; hitting it ends the turn and cannot be
  rescued by the snippet, so no committed turn depends on the clock [docs: Ruby Regexp documentation;
  measured: E27].
- **Kernel-like functions**: `puts`, `p`, `print` (to the turn's captured output, with Ruby's rules: `puts` writes
  an Array one element per line and `p` returns its argument), `format`, `finish!(answer)` (ends the snippet at
  once; the outcome carries `finished` and the answer), `caps` (the granted capability names, sorted), `help(cap)`
  (the manifest lines of a capability), `concurrently`.
- **Capabilities**: `cap.method(args)` performs an effect on the tool's target if the method is in the tool's
  manifest; anything else is `NoMethodError` with the manifest's methods as suggestions. Capability methods take no
  block. Effect errors arrive as `Rax::EffectError` and denials as `Rax::Denied`, which the snippet can rescue.
- **`concurrently { stmts; [e1, e2, ...] }`**: takes no parameters and must end in an Array literal; statements
  before it run first, and variables they assign stay inside the block. Each element runs in its own child Fiber
  (4.5); a child's effect waits until every child waits or is done, then all waiting effects go to the handler as
  one `Effects::Batch` with the children's positions. Not nested; an error in a child ends the whole call.

### 5.5 Errors the LLM sees

Errors are rendered in Ruby's wording, so the LLM's training on Ruby applies:

- Syntax errors: Prism's messages with line and column [measured: E27].
- `NameError` / `NoMethodError`: `undefined local variable or method 'lst'`, `undefined method 'fecth' for an
  instance of Notes`, with `Did you mean?` from `DidYouMean::SpellChecker` over the names in scope or the allowed
  methods; names longer than 64 bytes get no suggestions (the checker's cost grows with the product of the lengths:
  a 10 KB near-miss took 7.8 s in review).
- `Rax::Script::Unsupported`: what was used, and what to use instead.
- Every error names the snippet line and the source excerpt, from Prism locations (no `error_highlight` needed: it
  shows nothing for eval'd code [measured: E25]), in the form Ruby uses for an uncaught error:

  ```
  snippet:2: undefined local variable or method 'lst' for main (NameError)
    2 | lst.size
  Did you mean?  list
  ```
- A snippet can rescue the RAX errors (`StandardError` and below, with Ruby's hierarchy, plus `Rax::Denied` and
  `Rax::EffectError`); it can never rescue `SyntaxError`, `Unsupported`, `BudgetExceeded` or an internal error, and
  `ensure` does not run for them. A snippet outside the subset is rejected whole before anything runs.

Golden tests fix the exact texts (S4).

### 5.6 Budgets inside a turn

- **Steps**: every node evaluation and every block iteration costs 1; native methods cost by input size. The step
  budget is deterministic, so a replayed turn ends at the same point.
- **Sizes**: integer bits, string bytes and collection lengths per value; **allocated bytes** per turn,
  charged with the logical size (string bytes, 8 per element, 16 per Hash pair) of every literal and every new
  native result (an existing element a method returns, or the receiver a method like `<<` returns, is not new), so
  holding many cap-sized copies stops early; total environment bytes after the turn. All are logical sizes, never
  `ObjectSpace` measurements, so they are deterministic.
- **Nesting**: snippet bytes and AST depth are capped before evaluation; `Prism.parse` of deeply nested input raised
  `SystemStackError`, which is not a `StandardError` [measured: E15], so parsing is guarded. Every nested evaluation
  (through nesting, blocks and function calls) counts against `max_eval_depth` (128), so how deep a snippet may
  recurse never depends on the Ruby stack it runs on. A task Fiber's stack is small (its VM stack is 128 KiB by
  default, and that is the limit that binds): the most stack-hungry recursion through any block-taking method of the
  tables overflowed at an evaluation depth of 180 inside a Fiber [measured: E29], and a test checks every such method
  at the default. Raising `max_eval_depth` needs a larger `RUBY_FIBER_VM_STACK_SIZE`; if the stack still runs out, the
  turn ends with `BudgetExceeded`.
- **Functions**: at most `max_functions` (100) in the environment.
- **Output**: `puts`/`print`/`p` bytes per turn (`max_output_bytes`, 64 KiB); past it the output is cut, the
  outcome says so, and the snippet goes on (writing costs steps by size).
- **Effects**: a count per turn (`max_effects`, 1,000).
- **Wall time**: a backstop (`max_wall_ms`, off by default) checked every 1,024 steps; native methods are bounded by
  the size caps and weighing, and regexps by their timeout. With the default budgets the slowest worst case measured
  took up to 1.2 s (step-bound loops, two runs) and none grew memory by more than about 62 MB
  [measured: E28]; the person sets the backstop from these numbers.

A budget hit raises `Rax::Script::BudgetExceeded`; the turn aborts.

### 5.7 Session state and snapshots

The environment is `{locals: {name => value}, functions: {name => Func}}`. After a committed turn it is encoded as a
snapshot (`Rax::Script::Snapshot`): a canonical JSON document `{"format": "rax-snapshot/1", "objects": [...],
"locals": [[name, item], ...], "functions": [[name, signature, source], ...]}` where every Array, Hash and unfrozen
String is an entry of `objects` (`{"a": [...]}`, `{"h": [[key, value], ...]}`, `{"s": text}`, with `"frozen": true`
when frozen) and every place that holds one is `{"$ref": id}`, so aliasing and cycles survive. Objects are numbered
breadth first from the locals in order, so the same graph always has the same text and neither encoding nor
decoding recurses (a 100,000-deep value round-trips inside a Fiber). Decoding builds every object empty, fills
them, freezes what was frozen, and then encodes the result and requires the same bytes: only canonical text is
accepted. JSON numbers are not used for RAX numbers, because CanonicalJSON prints
`1.0` as `1` and rejects integers beyond 2^53: every Float is tagged with its shortest round-trip text
(`{"$f": "1.0"}`, `"-0.0"`, `"NaN"`), and every Integer outside ±2^53 with its decimal text (`{"$i": "..."}`).
Symbols (`$s`), frozen Strings (`$fs`, see 5.2), Ranges (`$r`), Regexps (`$re`: source and options, compiled
again and checked to be linear-time), Capabilities (`$cap`) and error values (`$err`) are tagged too. This **value encoding** is the only canonical form of a
RAX value: effect payloads (`payload_mac`, `idem_key`) use it as well, so `notes.write(1.0)` and `notes.write(1)` are
different requests. Decoding a snapshot gives an environment that behaves identically to the encoded one, aliasing, cycles, `-0.0`,
large integers and mutable values included (a property test, S7). Snapshots are blobs; `turn_commit` records the snapshot's name, so a committed turn always has
its state on disk.

### 5.8 Determinism

The interpreter has no access to time, entropy, the environment, object ids or hash seeds: `clock.now`,
`random.rand(n)` and `random.hex(n)` (n random bytes as hex text: a RAX String must be valid UTF-8) are effects of
class `recorded`. Hash iteration order is insertion order. Given
the same snippet, environment and effect results, a turn produces the same effect requests, output, outcome and
environment [inference; property-tested in S7]. This is what lets replay check divergence by comparing requests,
without the residual of the old design's world-view digests.

## 6. Models and the loop

### 6.1 The model interface (D-0009)

```ruby
module Rax
  ModelRequest  = Data.define(:system, :messages, :max_output_tokens, :stop, :options)
  #   system: String; messages: [{"role" => "user" | "assistant", "content" => String}]
  ModelResponse = Data.define(:text, :finish_reason, :usage, :raw_ref)
  #   usage: {"input", "cached_input", "output"} (integers, 0 when the server gives none)
end
# adapter: #complete(request) -> Rax::ModelResponse, raising Rax::ModelError with kind
#          :transient | :overloaded | :invalid; #name, recorded in model_request
```

`ModelRequest#canonical` is the request's CanonicalJSON text: the journal keeps it as the `model_request` blob, and
the conversation rebuilt from the journal must produce the same bytes (S8).

v1 adapters:

- `Rax::Model::Scripted`: returns responses from a list; used by every test.
- `Rax::Model::Replay`: returns the journaled responses of a session; used by recovery and audit.
- `Rax::Model::OpenAICompatible`: Chat Completions over `Rax::HTTPTransport` and `Rax::SSE` (built in the old S2) to a
  local server (llama.cpp, vLLM, Ollama), streamed with `stream_options.include_usage`. Plain http is allowed only to
  loopback; no API key header unless the configuration names a local token. Content deltas make the answer;
  reasoning deltas (`reasoning_content`) are dropped. 400, 401, 403, 404, 413 and 422 are `:invalid`; 429, 503 and 529
  `:overloaded`; other statuses, a broken connection, a stream that ends before a `finish_reason` and an error event
  in the stream are `:transient`. Its contract tests replay streams recorded from a local llama.cpp server
  (`test/fixtures/openai_compatible`) through a loopback server.

The adapter is configuration; the loop does not know which one runs. Using CLI agents as a model backend is left out:
Anthropic's documentation requires prior approval for third-party products that offer claude.ai login [docs: Claude
Agent SDK documentation, via the literature survey].

### 6.2 What the LLM writes

The model answers in text. A fenced block marked `ruby` (a line that is exactly ```` ```ruby ````, the code, a line
that is exactly ```` ``` ````) is the snippet; text outside it is commentary kept in the conversation. No fenced
block: a message to the person, and the loop waits for their reply. More than one block: only the first runs, and
the observation says so. `finish!(answer)` in a committed turn ends the task. This format does not depend on a server's tool-call
syntax, which differs between local servers [inference]. The conventions show one example reply with the fence lines
and say that nothing else marks code: without it a local model wrote bare Ruby, its own XML wrapper or its chat
template's tool-call syntax, and RAX solved none of S9's tasks; with it, 11 of 12 [measured: E30].

### 6.3 Context layout

| Order | Block | Changes | Content |
|---|---|---|---|
| 1 | system: conventions | per RAX version | RAX Script in brief: what is allowed, `caps`, `help`, `concurrently`, `finish!`, the output convention; no timestamps |
| 2 | system: index | per session | for every capability, method signatures (RBS-like) and one example |
| 3 | messages | append only | the person's task, assistant responses, observations |

The conventions are the text of `core/lib/rax/prompts/conventions.md`; the index lists every granted method as
`help` prints it. The prefix is fixed per session and the history is append-only, so a server with prefix caching
can reuse it [inference]. `usage.cached_input` is recorded per call where the server reports it.

### 6.4 Observations

One user message per turn, rendered only from journaled values:

```
<turn n="5" status="ok" steps="412" effects="2" k="q3Zk">
<value>[41, 4, "BUY MILK"]</value>
<output truncated="false">got: buy milk</output>
<changes>
+ todo : Array(3) ["buy milk", ...]
~ count : 3 -> 4
</changes>
<effects>
1 notes.list ok
2 chat.post denied rule=chat_needs_review
</effects>
</turn k="q3Zk">
```

`<` and `&` in every snippet-originated string become `&lt;` and `&amp;`; tags carry
`k = Keyed.observation_tag(keys, turn:, attempt:)`, which the snippet cannot compute, so printed text cannot forge a
frame. `changes` is exact: the interpreter knows its whole environment. A local is changed when the graph reachable from
it changed (its canonical encoding differs from the one taken before the turn), so a change made through an alias
is listed under every name that reaches it; `+ def`/`~ def` list functions; past a node budget a local is listed
as `?` (not compared) rather than guessed. Every field is size-limited (value and error 2,000 bytes, output 8,000,
50 lines of changes and of effects, 200 bytes a line) and marked when truncated. A failed turn shows `<error>` with
the text of 5.5 instead of `<value>`, and no changes (the session restores its snapshot); `finished="true"` marks
`finish!`. `Rax::Observation.render` builds this text from the outcome, the change list and the journal's effect
lines.

### 6.5 The loop

```ruby
class Rax::Loop
  def start(task)            # session_open, user_message
  def reply(text)            # after :waiting_user
  def step -> :continue | :finished | :waiting_user | :suspended
  def run(max_steps:) -> Rax::Loop::SessionSummary   # status, answer, turns, model_calls
end
```

A step makes one model request (up to three attempts for `:transient` and `:overloaded` errors, waiting 1 s and
2 s; each attempt is its own `model_request` record and each failure a `model_error`; `:invalid` or a third failure
suspends the session). An answer with a block runs one turn: `turn_begin`; the snippet runs in the handler's task
against the environment decoded from the last committed snapshot; `turn_end`; then `turn_commit` with the new
snapshot when the outcome is `:ok`, or `abort` (reason: the outcome's status) when it is not, so a failed turn
leaves the environment as it was; then the observation. `Rax::NeedsAttention` or a divergence aborts the turn and
suspends the session. `finish!` in a committed turn ends the task with its answer.

`Rax::Loop` is plain Ruby built on the public API (`perform`, `Rax::Script.run`, the session); a person can write
another loop with the same parts. v1 supports only this loop for recovery (section 7.5).

## 7. Journal, snapshots and recovery

### 7.1 Layout

```
$RAX_HOME/sessions/<sid>/lock            # flock(LOCK_EX | LOCK_NB), held for the process's life
$RAX_HOME/sessions/<sid>/journal.jsonl   # the record of truth, append-only
$RAX_HOME/sessions/<sid>/blobs/<name>    # snippets, model requests and responses, results, snapshots; 0600
$RAX_VAULT/                              # session keys, tool credentials, anchors; 0600
```

### 7.2 Records

The record format built in S2 stays: `{"v","n","sid","t","at",...,"sum"}`, one CanonicalJSON line each, `n` gapless,
`sum` = `"sha256:" + hex(SHA-256(canonical record without sum))`. Large or sensitive values are blobs named by
`Keyed.blob_name`.

| `t` | Main fields | Durable |
|---|---|---|
| `session_open` | `config_digest`, `config_ref` (the tools' manifests, the limits, `max_output_tokens`, the model options; recovery requires the same, replay builds its tools from it) | yes |
| `user_message` | `text_ref` | yes |
| `model_request` | `attempt`, `request_ref`, `adapter` | yes |
| `model_response` | `response_ref`, `finish_reason`, `usage`, `latency_ms` | yes |
| `model_error` | `attempt`, `kind`, `error_ref` | yes |
| `turn_begin` | `turn`, `attempt`, `code_ref`, `code_digest` | yes |
| `effect_intent` | `turn`, `attempt`, `seq`, `target`, `method`, `payload_ref`, `payload_mac`, `idem_key`, `class`, and in a batch `path` (`[position]` of the child) | by class (4.4) |
| `decision` / `approval_request` / `approval_decision` | `turn`, `attempt`, `seq` (and `path` in a batch) with `target`, `method`, `verdict`, `rule` / `payload_mac`, `idem_key` / `verdict`, `comment_ref` | no / yes / yes |
| `effect_result` | `turn`, `attempt`, `seq` (and `path`), `status` (`ok`, `denied`, `error`, `unknown`), `payload_mac`, `value_ref`, `error_ref` | by class (4.4) |
| `turn_end` | `turn`, `attempt`, `status`, `steps`, `effects`, `output_ref`, `output_truncated`, `finished`, `extra_blocks`, and `value_ref` (the value's snapshot text) with `shown_ref` (its text as the observation shows it), or `error_ref` | no |
| `turn_commit` | `turn`, `attempt`, `snapshot_ref`, `snapshot_digest`, `changes_ref` (the change lines of 6.4) | yes |
| `abort` | `turn`, `attempt`, `reason` | yes |
| `observation` | `turn`, `content_ref` | yes |
| `needs_attention` / `resolution` | `turn`, `attempt`, `seq`, `payload_mac` (and `idem_key` when recovery writes it) / `turn`, `seq`, `outcome: executed \| not_executed`, `by` | yes |
| `suspended` / `resumed` / `recovered` / `fail_stop` | `reason` / `by` / `from_turn` / `kind`, `detail_ref` | yes |
| `tail_truncated` | `at_n` (the position of the cut record), `bytes` | yes |

### 7.3 Durability

The ordering rules of the old design stay: a blob is written (temp, fsync, rename, directory fsync) before a record
names it; a durable record is fsynced and the anchor `(n, sum)` written before the handler's next step; a torn last
line beyond the anchor is truncated and journaled; a journal shorter than its anchor is `JournalCorrupt`; an fsync or
anchor failure suspends the session at once and is never retried as success.

The anchor lives in the vault (`$RAX_VAULT/anchors/<sid>.json`, beside the session's keys), so rewriting a session
directory cannot hide a rollback: opening a journal checks every line, then that the record the anchor names exists
and has the anchor's sum (a rewritten tail with valid checksums fails here). An fsync or anchor failure raises
`Rax::JournalFailure`; the journal refuses every later append and the loop stops as `:suspended` without writing.
`Rax::Session` holds the lock (`flock`, `SessionLocked` for a second process) and checks every blob the journal
names when it opens a session. `$RAX_HOME` defaults to `~/.local/share/rax` and `$RAX_VAULT` to `$RAX_HOME/vault`.

### 7.4 Keyed values

`Rax::Keyed` (S1, labels since S2): `payload_mac`, `idem_key`, `code_digest` (`"code:"`), `blob_name` (`"blob:"`),
`output_digest` (`"out:"`), `observation_tag` (`"obs:"`). Keys are per session and live in the vault.

### 7.5 Recovery (G3)

1. Take the lock, verify the journal (checksums, sequence, anchor, blobs).
2. The current state is the snapshot of the last `turn_commit` and the conversation rebuilt from the journal.
3. The last turn, if it began and was not committed or aborted:
   - every outward effect with an intent and no result becomes `needs_attention` (the person resolves it with
     `rax resolve`; until then the session stays suspended);
   - then the turn is aborted and journaled as such; its partial environment is never restored.
4. A model request without a response is resent (an `llm` effect; the cost is recorded).
5. `recovered{from_turn}` is journaled; the loop continues. The observation of the aborted turn lists every outward
   effect that completed in it, with its result (and every resolved `needs_attention` with its outcome), so the LLM
   does not repeat work that already happened; `idem_key` only deduplicates an identical retry. S10 tests this.

`Rax::Loop.recover` does these steps; it refuses tools, limits or options other than the session's. A model response
whose block never began a turn runs that block (nothing of it has happened); a crash before the task was recorded
leaves a loop that takes the task again; a finished task stays finished. `rax resolve SID TURN SEQ
executed|not_executed` (or `Rax::Loop.resolve`) records a resolution, and `resumed` when none is left. Observations
are rendered from journal records alone (`Rax::Conversation.observation`: `turn_end`, the change lines of
`turn_commit`, the effect records), by the live loop and by recovery alike, so a turn whose observation was not yet
written gets the same one after a crash.

Recovery repeats no turn and therefore no effect: committed turns are represented by their snapshots. This is the
"snapshot plus journal" form of D-0009; in a 2026 crash-recovery study, correctness depended on when tool results were
persisted [docs: arXiv 2612.00477, via the literature survey].

### 7.6 Audit and replay verification

`rax replay <sid>` (`Rax::Audit.replay`) re-runs every turn that has a `turn_end` from the previous committed
snapshot, with the tools rebuilt from the session's manifests (their adapters never run) and the journal's effect
results, and checks, per turn, that the effect requests (by `payload_mac`), the outcome's status, steps, value or
error, the output and the resulting snapshot equal the journal's. A difference is
a divergence: it means an interpreter or RAX bug, or a changed RAX version, and is reported with turn, seq and field
path, never values. Audit is reading the journal and the snapshots; replay proves they agree.

## 8. Policy and approvals

- Rules over `(target, method, args predicates)` with verdicts `allow`, `ask`, `deny`; the strongest match wins
  (`deny` > `ask` > `allow`). Defaults: `read` and `recorded` effects allow, `outward` effects ask, unknown targets
  deny (the handler refuses them before the policy). `Rax::Policy.new([Rax::Policy::Rule.new(name:, target:,
  method:, matching:, verdict:)])`: target and method are a name, a list or `"*"`; `matching` is the person's own
  predicate over the frozen arguments. The decision record names the rule.
- An `ask` needs no freezing: the task Fiber is already suspended in `perform`. `Rax::Terminal::Approver` prints the
  request (capability, method, the arguments as RAX prints them, the start of its `payload_mac`) and reads the
  person's answer: its first word decides (`y`/`yes` allow; anything else denies) and the rest is a comment, kept as
  the decision's `comment_ref`.
- Every byte RAX writes to the terminal goes through `Rax::Terminal.sanitize` (C0 controls other than tab and
  newline, DEL, C1 controls and the Unicode bidirectional and invisible format characters are shown escaped, as
  `\e` or `\u{202e}`; invalid UTF-8 becomes `?`), and every prompt starts with a reset (`ESC [0m`), the one escape
  RAX writes itself.
- A pending approval does not survive the process; after recovery the turn is aborted (7.5) and the LLM sees the
  abort.
- Information-flow labels on values (CaMeL-style) are later work; the interpreter makes them possible because every
  value's origin is known [inference].

## 9. Security model

### 9.1 Why the boundary is the interpreter

Untrusted Ruby inside the same VM cannot be contained: code reached the host's policy through `Ruby::Box.main.eval`,
`ObjectSpace` and `TracePoint#disable` [measured: E8], and a non-main Ractor rewrote a main Ractor's method, wrote
`ENV`, spawned processes and read a secret from `/proc/self/mem` [measured: E24]. Language-level sandboxes in other
languages keep being escaped (smolagents CVE-2025-5120 and CVE-2025-9959; CrewAI CVE-2026-2275 and CVE-2026-2287)
[docs: literature survey]. RAX therefore never runs the LLM's code as Ruby. The snippet is data that `Rax::Script`
interprets; it can do only what the interpreter's tables allow.

### 9.2 Threats

| # | Threat | Mitigation | Test |
|---|---|---|---|
| T1 | An interpreter bug lets a snippet reach a real Ruby object or method | deny-by-default nodes and methods; result type check after every native call; no Ruby object other than a RAX value is ever bound in the environment | the escape corpus (S4, S5, S6): reflective calls, `send` spellings, constant access, string-to-symbol, frozen-state tricks, printing and comparing capabilities; the spy proves no call outside the tables |
| T2 | A memory-safety bug in a native method fed attacker data | Ruby pinned to 4.0.10, which fixes the regexp and case-conversion RCEs of 4.0.0-4.0.9 [docs: ruby-lang.org, 2026-11-18]; a small method table; size caps before calls; regexp timeouts; following Ruby security releases | the pin check in `make verify` |
| T3 | Resource exhaustion by the snippet | step, size, output and effect budgets (5.6); size pre-checks | budget tests with worst-case snippets |
| T4 | Prompt injection steers effects | policy and approval on every outward effect; credentials only inside adapters; destinations from configuration, never from arguments | policy tests; adapters' destination tests |
| T5 | Snippet output forges an observation frame | escaping and the keyed tag (6.4) | golden observation tests |
| T6 | Tool adapters misused through their arguments | adapters are trusted code with typed manifests; host-file adapters confined beneath a configured root; no redirects followed | adapter tests |

### 9.3 Residual risks

- The harness process holds the session keys and tool credentials and runs with the user's rights. A T1 or T2 bug is
  a full compromise of that user. **Operational rule**: run RAX as a user, or in a container, that holds nothing else
  of value; give tools credentials with limits made for RAX. Running the whole harness under bubblewrap or Landlock as
  defence in depth is later work (section 14).
- A crash of the VM takes the session down (a scheduler misuse aborted the VM [measured: E26]); recovery (7.5) is the
  answer, not isolation.
- Prompt injection can still make the LLM ask for harmful but allowed effects; approvals are the last line.

## 10. Budgets

| Budget | Scope | Enforced by |
|---|---|---|
| steps, sizes, output, effects | turn | the interpreter (5.6) |
| wall time | turn (effect and approval time excluded), plus an effect-time cap | the loop |
| tokens (input, cached input, output) | session | the loop before each `llm.invoke`; exceeding suspends with `budget` |
| turns, model calls | session | the loop |
| model attempts | call | the loop: transient and overloaded errors back off up to `max_model_attempts` (3), each its own `model_request` |

Session budgets are `Rax::Loop::Budget` (`max_turns`, `max_model_calls`, `max_input_tokens`, `max_output_tokens`,
none by default), checked before each model call from the journaled usage; the first one used up suspends the
session with reason `budget: <which>`. They are not part of the session's configuration: recovering with larger
budgets continues the session. A turn's wall time (`max_wall_ms`) leaves out the time spent in effects and their
approvals, which has its own cap (`max_effect_ms`); both are off by default and the clock is read only when one is
set. Time is not replayed: for a turn a time budget stopped, `rax replay` checks the effect requests it made up to
the step it stopped at, and nothing else.

## 11. Testing and verification

- `make verify` is the one entrypoint: the Ruby pin check, then every minitest file with warnings on.
- Tests never call a real model or the network; models are `Scripted` or `Replay`; HTTP goes to a loopback fake.
- **Golden tests**: error texts (5.5), observations (6.4), the context prefix (6.3).
- **Property tests**: snapshot round trip with aliasing and cycles; determinism of a turn under the same inputs;
  CanonicalJSON (S1).
- **Escape corpus**: snippets that try to reach Ruby outside the tables; each must end in `Unsupported`,
  `NoMethodError` or a budget error, never in a real call. **The spy**: in tests only, a `TracePoint` on `:call` and
  `:c_call` enabled while the interpreter runs a corpus snippet records every Ruby method entered; none may belong to
  `IO`, `File`, `Dir`, `Process`, `ObjectSpace`, `Binding`, `Method`, `Signal`, `GC`, `RubyVM`, `Marshal` or
  `Ractor`, nor be one of the evaluating, reflective, process or loading methods (`eval`, `instance_eval`, `send`,
  `public_send`, `method`, `define_method`, `const_get`, `instance_variable_get`, `system`, `spawn`, `exec`, `open`,
  `require`, `exit`, ...). A second test checks that every method-table entry comes from its value class (or
  `Numeric`, `Comparable`, `Enumerable`) and is none of those. (A TracePoint is fine here: the snippet is not Ruby
  code and cannot reach it.)
- **Crash tests**: fault injection at the journal's write layer around every durable record; recovery must repeat no
  effect.
- **Model contract tests**: the OpenAI-compatible adapter against streams recorded from a local server on this
  machine (no key needed).

## 12. Alternatives considered

| Alternative | Why not (v1) |
|---|---|
| The old design: native CRuby guest under bubblewrap, seccomp and cgroups, `eval` of LLM code | It was measured to work, but it needed a provider client in the core (D-0007 removed it), process supervision, a guest protocol and a replay residual; the interpreter makes the guest unnecessary (D-0008). Kept as the fallback if S9 shows the subset is too small. |
| `eval` inside a Ractor, `Ruby::Box` or under refinements | Not boundaries [measured: E8, E13, E24]. |
| The LLM owns the loop; RAX as an MCP server for an external agent | The harness would live outside Ruby; OpenAI moved its Codex harness off MCP because MCP could not express session features [docs: literature survey]. An MCP front for RAX is later work. |
| JSON tool calling only (no code) | Loses parallel fan-out and keeping data in variables, where code actions beat JSON in 2026 measurements [docs: arXiv 2608.06370, via the survey]; it is the S9 baseline. |
| Python as the LLM's language | The concept is Ruby; S9 measures whether the LLM writes the subset well enough. |

## 13. Plan

One subsection per step of `docs/roadmaps/core.md`, each sized for one implementation. `[ ]` marks a threshold the
person sets after measurement.

### S1: Foundation (done)

Content as built: `Rax::CanonicalJSON`, `Rax::SessionKeys`, `Rax::Keyed`, `Rax::EffectRequest`; Ruby pinned with
`make verify`.

### S2: Retire the guest path and keep what serves this design

Content: remove `Rax::TreeDigest`, `Rax::Epoch`, `Rax::EpochBundle` and their tests (the guest bundle is gone), and
`Rax::Provider`, `Rax::Provider::Anthropic`, `Rax::LLMRequest`/`LLMResponse` and `Rax::Conversation` with their tests
and fixtures (D-0007). Keep `Rax::HTTPTransport`, `Rax::SSE`, `Rax::Journal`, `Rax::BlobStore` and the Keyed labels.
Update the boundary test: the old rule "the core never loads Prism" goes (the interpreter uses Prism); the rule
"no provider SDK" stays.
Acceptance: (1) `make verify` passes; (2) nothing under `core/` or `test/` references the removed classes; (3)
loading the core loads no provider SDK.

### S3: Effects

Content: `Rax::Effect`, `Rax::EffectResult`, `Rax.perform`, the handler pipeline of 4.3 with in-memory adapters,
effect classes, journaling of intents and results, replay mode with the request check, `clock` and `random` effects.
Acceptance: (1) a scripted task Fiber performing read, outward and recorded effects produces the records of 7.2 in
order; (2) in replay mode the same Fiber gets the recorded results and no adapter is called; (3) a changed request in
replay is a divergence naming turn and seq; (4) a denied effect raises `Rax::Denied` in the Fiber.

### S4: RAX Script core

Content: guarded Prism parsing with the snippet-size and AST-depth caps, the node table of 5.3, the values and value
rules of 5.2 without capabilities, locals, control flow, `begin`/`rescue`, the step budget, the errors of 5.5 with
golden tests, the first escape corpus over nodes.
Acceptance: (1) golden error texts; (2) every corpus snippet ends in `Unsupported`, `NameError` or a budget error, and
the spy (9.2) records no call outside the interpreter; (3) an infinite loop stops at the step budget at the same step
on every run.

### S5: Core methods, iterators and budgets

Content: the core method tables of 5.4 as `bind_call` entries with output-size bounds, the iterators, regexp
literals, `format`, the size, depth and allocated-bytes budgets of 5.6, and the escape corpus over methods.
Acceptance: (1) results of allowed methods equal Ruby's on a generated corpus; (2) every corpus snippet ends in
`Unsupported`, `NoMethodError` or a budget error, and the spy records no method outside the tables; (3) worst-case
snippets for each budget stop before exceeding their cap, and the measured worst-case wall time per budget is
reported so the person can set the backstop.

### S6: Capabilities, output and concurrency

Content: tool manifests (methods, argument schemas, effect class, destination from configuration), `Cap` values,
`caps`, `help`, capability calls as effects, `puts`/`p`, `finish!`, `concurrently`.
Acceptance: (1) a snippet calling two tools concurrently produces one batch, journaled in a fixed order under random
adapter latencies; (2) an argument outside the schema is an error without an intent; (3) the escape corpus grows by
capability tricks and still passes.

### S7: Session state

Content: `def` functions, the environment, the snapshot encoding of 5.7, restore, the exact change list, the
observation renderer of 6.4.
Acceptance: (1) the snapshot round-trip property test over 10,000 generated environments (aliasing, cycles, every
tagged type); (2) the determinism property test: the same snippet, environment and effect results give the same
requests, output and snapshot; (3) golden observations, including a forged-frame attempt.

### S8: Loop and models

Content: `ModelRequest`/`ModelResponse`, `Scripted` and `Replay` models, `Rax::Loop` (snippet extraction, turns,
observations, finish, waiting for the person), the context layout of 6.3, the `OpenAICompatible` adapter over the
transport with retries as their own `model_request` records.
Acceptance: (1) a scripted session runs to `finish!` and its journal has the records of 7.2 it should; (2) the
conversation rebuilt from the journal is byte-identical to what each request sent; (3) adapter contract tests against
streams recorded from a local server; (4) no network in tests.

### S9: Walking skeleton with a local model (G6)

Content: run tasks with a local model through RAX, with tasks written by someone other than the subset's designer
and oracles fixed before any run; a baseline arm runs the same tasks with the same tools through the server's JSON
tool calling. Send-back criteria are recorded before the first run.
Acceptance: per task and arm: success, turns, input/cached/output tokens, subset violations (`Unsupported` errors) per
turn, effects that would ask under the default policy. The results decide which nodes and methods to add, the output
format (6.2) and whether the subset is viable (else section 12's fallback).

### S10: Journal durability and recovery

Content: the lock, `verify!`, the anchor, the torn-line rule, fsync failure handling, recovery of 7.5,
`needs_attention` and `rax resolve`, `rax replay` of 7.6, crash tests.
Acceptance: (1) fault injection at every durable write: recovery never re-runs an outward effect and never loses a
committed turn; (2) `rax replay` reports zero divergences on every S8/S9 session journal; (3) a rolled-back journal is
`JournalCorrupt`.

### S11: Policy and approvals

Content: rules and defaults of section 8, the terminal prompt with the sanitizer, approval records.
Acceptance: (1) deny > ask > allow over a rule-table test; (2) every byte written to the terminal passes the
sanitizer (a test with escape-sequence payloads); (3) a pending approval at a crash leads to an aborted turn after
recovery.

### S12: Budgets and the re-run

Content: session budgets of section 10; re-run S9's tasks on the full stack with the same metrics.
Acceptance: budgets stop sessions deterministically; S9's metrics are reported for the full stack beside S9's.

## 14. Deferred (`docs/roadmaps/core-later.md`)

- An MCP or ACP front so an external agent can drive RAX's loop or call RAX Script as a tool.
- Information-flow labels on values and label-aware policy (the CaMeL/FIDES line).
- Durable approvals that survive restarts; fork and rewind from snapshots.
- More of Ruby in the subset (lambdas, blocks for user functions, structs) as S9 shows the need.
- Defence in depth: the harness process under bubblewrap or Landlock, dedicated users.
- Journal hash chain, HMAC and encrypted blobs; a daemon with several sessions.
- Skills: functions promoted to reusable, reviewed code with provenance.
- The sandboxed native CRuby guest of the old design, if S9 shows the subset is not viable.

## 15. Literature behind this design

Summarized from the 2026 survey `/home/olares/research/reports/RAX 設計見直しの最新論文.md` (outside the repository):
in controlled comparisons the harness changes pass rates little and tokens and cost a lot (up to about 40 times);
ETAS (arXiv 2607.17780) types tool calls, model calls and approvals as effects with handlers, the closest prior work;
"program owns the loop" designs (LLM-as-Code, Jac/byLLM) appeared in 2026; deterministic monitors outside the model
were the only defences that held under adaptive prompt injection (Progent, DRIFT; "The Attacker Moves Second",
USENIX Security 2026); durable-execution products record LLM and tool calls as steps and resume, and 2026 research
treats unknown effect outcomes as needing attention rather than claiming exactly-once. Most of these were read at
abstract level; the survey marks which.
