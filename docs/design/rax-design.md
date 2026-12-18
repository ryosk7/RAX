# RAX (Ruby Agent Execution): v1 design

Status: the canonical design RAX v1 is built to (D-0005, as corrected by D-0006). It replaces the earlier Japanese
design (version 2.0). Scope:
what steps S1-S13 of `docs/roadmaps/core.md` need; everything else is summarized in section 14 and waits in
`docs/roadmaps/core-later.md`.

## 0. Decisions and evidence legend

### 0.1 Binding decisions (the files in `docs/decisions/` are authoritative)

| ID | Short form |
|---|---|
| D-0001 | Ruby's language features are the harness; enforcement lives in a minimal trusted Ruby core outside the VM; the agent VM is native CRuby 4.0.x under bubblewrap + seccomp + cgroup v2 + rlimits, not ruby.wasm; replay must match effects and results, divergence fail-stops, a budget cutoff is an abort, recovery replays the journal; the host is Ruby. |
| D-0002 | The person accepted the earlier design's recommendations U1-U18 and asked for the LLM-side first wall M1-M5. Outcomes still in force appear inline; D-0003 to D-0006 supersede U4, U5, U7, U15 and U18 where they differ. |
| D-0003 | Provider adapters call HTTP APIs with the standard library's `Net::HTTP` and read SSE themselves; no provider SDK in the core. Retries, stream assembly and error classification are RAX's own; API drift is caught by contract tests on recorded responses. |
| D-0004 | Claude goes through the native Anthropic Messages API, never the OpenAI compatibility layer. Other providers get one OpenAI-compatible adapter later (core-later S8). Both sit on one transport. |
| D-0005 | v1 = what G1-G3 and G7 need, plus basic budgets (G4). Journal integrity is ordering + per-record checksums; approvals are blocking prompts; effects are deduplicated by idempotency key and an unknown outcome goes to the person; one session per process; no toolchain helper (the core records the code's byte digest). G5 and G6 leave v1. |
| D-0006 | Corrections to D-0005: minimal pins (8.5), output digests, a fuller world view with `fp` (4.4), a minimal journal anchor (7.2); G3 with its residual. Egress defined per method, destinations only from configuration (4.7): **D-0006 replaces D-0002's U15 for v1, with no egress library in v1**. Sanitized terminal writes. S3 and S13 measure more. Attenuation moves to core-later S15. |

### 0.2 Evidence legend

| Marker | Meaning |
|---|---|
| [measured: En] | Observed by running a spike or a reviewer's script; entry `En` of `docs/design/evidence.md` says what, on what, and the result. One machine, single or few runs, no variance statistics. |
| [docs: X] | Stated by a primary source (documentation, NEWS, source, paper); listed in `docs/design/evidence.md`. |
| [inference] | A design judgment of this document. |
| [unverified] | Needed, not yet run; checked by the acceptance tests of section 13. |

`[ ]` marks a performance threshold the person fixes from measurements (U3). Correctness conditions are never
thresholds.

---

## 1. Goals and non-goals

### 1.1 Goals

RAX runs the Ruby code an LLM writes each turn inside one persistent CRuby session. The LLM acts by writing a snippet,
not by emitting tool-call JSON. Every outward effect passes through the trusted core.

| # | Goal | v1 |
|---|---|---|
| G1 | The LLM's code runs in a CRuby session that keeps locals, methods, classes and objects across turns. | yes (S7) |
| G2 | Every external effect is authorized in the core and journaled. The guest holds no credentials, network or host files. | yes (S4-S6, S11, S12) |
| G3 | The journal is the only record. Killing the guest loses nothing: replay restores the state. Replay and recovery cause no external effect. A replayed turn that differs in its effects, outcome, captured stdout/stderr or world view (including `fp`, to its traversal bound) is detected and fail-stops; outside the residual listed in 8.5, what the LLM saw and the recovered state never silently differ. | yes (S7-S10, S12) |
| G4 | Runaway CPU, memory, tasks, disk, wall time and tokens stop at host-enforced budgets. | basic budgets (S13); cost and rate budgets are core-later S6/S7 |
| G5 | Small context: cache-friendly prefix, reference-centred world view, lazy loading, judged by cost per task. | **leaves v1** (core-later S7); v1 keeps the append-only order S2 needs |
| G6 | Verified code promoted to skills with provenance, guards and dependency hashes. | **leaves v1** (core-later S10) |
| G7 | **The LLM can solve real tasks through RAX's Ruby API** (success, turns, tokens, self-correction). The central hypothesis. | yes, measured first (S3) |

### 1.2 Non-goals

- **A trust boundary inside one VM.** Code in a `Ruby::Box` rewrote a host policy decision and read a host secret
  [measured: E8]; a capability granted by refinement leaked through `define_method` and `eval("using ...")`
  [measured: E13]. Every in-guest mechanism is a cooperative guard rail.
- **A fully deterministic guest.** No way was found to set CRuby's `String#hash` seed from outside [measured: E10]. v1
  relies on recorded results, recorded concurrency order, minimal pins (a per-turn seed; clock and entropy as recorded
  effects, 8.5) and divergence detection, and states what it cannot see (the residual of 8.5).
- Fine-grained information-flow control, running on wasm (section 12), recovery from process snapshots, and any claim
  that RAX beats a Python code agent (that is measured, not assumed).

### 1.3 Ruby features and their roles

D-0001's features each get a concrete job; none is a security mechanism [inference]. v1 builds what its steps need;
the rest is staged, not dropped.

| Feature | Role | When |
|---|---|---|
| Fiber | The turn Fiber stops at an effect so the driver does all frame I/O in one loop; scheduler children batch effects; `sleep` becomes a timer effect replay does not wait for | v1 (S8) |
| `Fiber::Scheduler` | The deterministic scheduler (5.5) | v1 (S8) |
| `BasicObject`, `define_method`, `method_missing` | Capability proxies built from manifests | v1 (S8); attenuation as singleton classes is core-later S15 |
| `Random.srand`, `Module#prepend` | Determinism pins: the per-turn seed; `Time.now`, `Process.clock_gettime`, `SecureRandom`, `Random.urandom` as recorded effects (8.5) | v1 (S7, S8) |
| Binding, objects | The session state | v1 (S7) |
| `GC.stat` | Per-turn allocation and GC-time deltas for the LLM (monotonic counters) [measured: E20] | v1 (S7) |
| `Thread.handle_interrupt` | Protects the driver's frame writes from `Thread#raise` [measured: E20] | v1 (S7) |
| Prism | Intake in an epoch-pinned helper; the core never loads Prism | core-later S1 |
| refinements | Per-skill and per-snippet API dialects | core-later S2 |
| ISeq | Skill cache, only if measured to pay off | core-later S14 |

### 1.4 Prior work and novelty

Replay by recorded results and a Fiber scheduler made deterministic by recorded order follow Temporal's Ruby SDK; code
as the action space follows CodeAct; typed tool APIs called from code follow Cloudflare Code Mode; policy outside the
boundary follows AgentSpec and CaMeL [docs]. The novelty claimed is narrow [inference]: durable execution whose control
code is LLM-written at run time and stored in the journal, with divergence detection, idempotency keys bound to
resource and payload, epoch-pinned replay and adversarial non-determinism handled explicitly. Golem-style recording of
wasm host calls is not compared yet, so no claim is made against it.

---

## 2. Glossary

| Term | Definition |
|---|---|
| Core | The host Ruby process running one session: LLM loop, context assembly, policy, approvals, broker, journal, sandbox supervision. Trusted; unreachable from the guest. |
| Guest | One native CRuby process in the sandbox running the epoch bundle's Ruby with `--disable-gems`. Untrusted, its driver included. |
| Epoch bundle | A copy of the pinned Ruby install plus vendored gems, named by the tree digest of its content, read-only; run as `ruby --disable-gems -I <gem lib> ...`. |
| Epoch | The versions that affect guest execution (bundle, guest runtime, protocol, sandbox profile with replay-relevant budgets, tool manifests), identified by `epoch_id`. A turn replays in the epoch that recorded it. |
| Session | One conversation and its state; `sid` (UUID v4); one persistent Binding. |
| Turn / attempt | A turn executes one snippet; its number is committed turns + 1. An attempt is one try of a turn; `turn_begin` is fsynced before `turn_start`, so attempt numbers are never reused. |
| Effect | Anything acting outside the guest or bringing a value in: a tool call, a capability method, a timer, a capability lookup, `help`. The guest sends effects in batches; a single effect is a batch of one. |
| Capability / handle | Authority over a resource: a row of the core's handle table, an unguessable handle (`HMAC(K_handle, grant_n)`, >= 128 bits) naming it, and a guest-side proxy. A handle is a lookup key, not proof of authority. |
| Journal | The session's append-only JSONL event log, the only record of truth. A **durable** record is fsynced, and the anchor updated, before the core's next step (7.3, 7.6). |
| Anchor | A small file outside `sessions/` holding `(n, sum)` of the last durable journal line; a journal shorter than it, or disagreeing with it, is corrupt (7.2). |
| Commit / abort | Commit = `turn_commit` written; only committed turns replay. Abort = ending a turn early and killing the guest; its partial state is discarded. |
| Divergence / fail-stop | Divergence: during replay an effect request, the effect count, the outcome, the stdout/stderr digests or the world-view digest differs from the journal. Fail-stop: stop the session without any new external effect. |
| Pin | A cooperative guest override that makes a non-deterministic source reproducible: the per-turn seed, or a source turned into a `recorded` effect (8.5). A snippet can undo a pin; that only makes its values unpinned. |
| World view | The guest's summary of session state (locals, globals, main's instance variables, constants, methods, handles), built inside the turn by a safe printer with a bounded content digest `fp` per entry; its canonical digest is journaled and compared on replay (4.4). |

---

## 3. Architecture

### 3.1 Components

```
+-- rax core (Ruby, one process per session, trusted) ------------------------------------+
| flock(sessions/<sid>/lock)                                                               |
| LLM loop -> context assembly -> Anthropic adapter -> transport (Net::HTTP + SSE) -> LLM  |
| intake (size, code_digest = HMAC(K_digest, "code:" + bytes); no Prism)                   |
| session controller (state machine, frame checks, effect count, fd 1/2 digests, freeze)   |
| broker -> policy (deny > ask > allow) -> approval prompt (terminal, sanitized writes)    |
|        -> tool adapters (manifests, configured destinations, timeouts, echo scan) -> out |
| journal (JSONL, checksums, ordered fsync, anchor)  blob store  vault  sandbox supervisor  |
+---+--- fd 3 core->guest, fd 4 guest->core, fd 1/2 data, fd 0 = /dev/null ----------------+
    | spawn -> systemd-run --user --scope -> bwrap --args 8 --seccomp 9
====+=============== OS sandbox boundary (the trust boundary) ===============================
    v
+-- guest (CRuby 4.0.x from the bundle, pid 2 in its pid namespace, untrusted) -----------+
| / ro, /opt/ruby ro, /opt/rax/{gems,guest} ro; sized tmpfs /tmp /home/agent /dev/shm;     |
| no network. Driver, persistent Binding, deterministic scheduler, effect layer,           |
| capability proxies, forbidden-operation overrides, world-view builder, LLM snippets      |
+------------------------------------------------------------------------------------------+
```

### 3.2 Trust boundaries

| Boundary | Trusted | Untrusted | What crosses |
|---|---|---|---|
| B1 OS sandbox | core | the whole guest, driver included | JSON frames on fd 3/4; bytes on fd 1/2 (data only); read-only bound files |
| B2 outside world | core | LLM responses, tool responses, documents | canonical requests; responses as untrusted data |
| B3 the person | the approver at the core's terminal | - | sanitized terminal output (every byte, 4.9) and decisions bound to requests |

The driver shares heap and fds with the snippet; a snippet forged a frame with `IO.for_fd(4).syswrite`
[measured: E3]. The core treats every guest frame as attacker input.

### 3.3 One turn

1. The LLM loop builds the request, journals `llm_request` (durable), streams the call, stores the complete response
   as a blob and journals `llm_response` (durable).
2. For each `run_ruby` tool use, intake checks size and computes `code_digest`; the controller journals `turn_begin`
   (durable).
3. The controller thaws the guest's cgroup and sends `turn_start` with the turn's seed (8.5); the guest seeds `Random`
   and evaluates the snippet in the persistent Binding on a fresh turn Fiber.
4. An effect makes the guest send `effect_request` (a batch) and suspend. The broker validates, canonicalizes and
   authorizes each item; on `:ask` the guest is frozen and the person prompted (`approval_request` and
   `approval_decision`, both durable). For each allowed item: `effect_intent` (durable), the adapter runs,
   `effect_result` (durable). Results return in batch order.
5. The snippet ends; the guest flushes `$stdout`/`$stderr`, builds the world view inside the turn and sends `turn_end`.
   The controller freezes the guest, drains fd 1/2 and computes the output digests (6.1), checks turn, attempt, nonce
   and its own effect count, validates the world view, and journals `turn_end` and `turn_commit` (durable).
6. The observation is rendered from journal values and the sanitized world view, stored as a blob, and appended as the
   `tool_result` of that `run_ruby`.

---

## 4. Trusted core components

Types are `Data.define`. Only JSON crosses between core and guest; the core never `Marshal.load`s untrusted data.
Built in S1: `Rax::CanonicalJSON`, `Rax::SessionKeys`, `Rax::Keyed`, `Rax::EffectRequest`, `Rax::TreeDigest`,
`Rax::Epoch`, `Rax::EpochBundle`. Built in S2: `Rax::LLMRequest`, `Rax::LLMResponse`, `Rax::Provider` with
`Rax::Provider::Anthropic`, `Rax::HTTPTransport`, `Rax::SSE`, `Rax::Conversation`, and minimal `Rax::Journal` and
`Rax::BlobStore`.

### 4.1 Common types

```ruby
module Rax
  EffectRequest = Data.define(:cap_kind, :resource_id, :scope_digest, :method, :args)  # canonical form (S1)
  EffectItem    = Data.define(:turn, :attempt, :seq, :path, :target, :method, :args, :request, :payload_mac, :idem_key)
  #   target: {tool: "notes"} | {handle: "..."}; path: scheduler Fiber path ("0" turn Fiber, "0.1" first child)
  Decision      = Data.define(:verdict, :matched_rules, :policy_version)       # :allow | :deny | :ask
  EffectResult  = Data.define(:seq, :status, :value, :error, :source)
  #   status: :ok | :denied | :error | :unknown;  source: :live | :journal (replay) | :dedup
  TurnOutcome   = Data.define(:turn, :attempt, :status, :value_preview, :error, :effects, :outcome_hash,
                              :world_view_digest, :output_digests, :stdout_ref) # status: :ok | :raised | :aborted
end
```

Plain digests are `"sha256:<hex>"` and only of values that may be public; keyed values are HMAC-SHA256 as
`Rax::Keyed` returns them (lowercase hex; `idem_key` as `ik_` + base64url).

### 4.2 Process model

- **One core process per session** (D-0005). It holds the session lock for life (so it exits on `NeedsResolution`,
  8.4) and owns LLM loop, broker, journal, guest supervision and the approval prompt. A daemon is core-later S6.
- The main thread runs the state machine and is the journal's only writer; it waits on the guest with
  `IO#wait_readable` / `IO.select` under deadlines. Helper threads only read and digest fd 1/2 (6.1) and run the adapters
  of one batch (4.7); they never write the journal. The LLM call blocks the main thread while the guest is frozen.
- The guest is spawned from the main thread: `--die-with-parent` uses `PR_SET_PDEATHSIG`, whose "parent" is the
  creating thread [docs: prctl(2)]; a guest spawned from a short-lived thread outlived it by 50 s [measured: E18].
- If the core dies, bwrap dies, and with it the pid namespace and every guest process [measured: E5]. A restarted core
  kills any leftover scope of the session (the scope is named after `sid`), then runs `recover!` (8.3).

### 4.3 LLM loop and provider

**4.3.1 The conversation of record is the append-only list of provider-native messages.** The provider's response
JSON (content blocks, `stop_reason`, `usage`, model, id) is stored unchanged; text, thinking blocks with signatures and
`tool_use` ids and inputs are never rebuilt. The next request's `messages` = the previous request's messages + the
assistant message made of the stored blocks + one user message with the new `tool_result` blocks (or the person's
text). History is never rewritten: prompt caching matches prefix bytes and thinking blocks must be returned unmodified
[docs: Claude docs, prompt caching and extended thinking]. `llm_request` stores the full request bytes as a blob, whose
name is their keyed digest (7.4); a test fixes that one journal always rebuilds the same request bytes. **Cache breakpoints (4.4) are
applied only at serialization** and are not part of the conversation of record: the record holds the messages without
`cache_control`, and the adapter places the markers by position, so the request bytes are a pure function of the record
and the breakpoint placement [inference].

```ruby
module Rax::Provider
  def serialize(request) -> String        # the exact request bytes, markers included (CanonicalJSON)
  def complete(request: Rax::LLMRequest, on_event: nil) -> Rax::Provider::Completion(native:, ttft_ms:)
  def response(native, raw_ref:) -> Rax::LLMResponse   # after the native JSON is stored as a blob
  def classify_error(e) -> :rate_limited | :overloaded | :transient | :invalid | :auth | :refusal
end
# LLMRequest  = Data.define(:model, :system_blocks, :tools, :messages, :cache_breakpoints, :max_output_tokens, :options)
# LLMResponse = Data.define(:raw_ref, :content, :stop_reason, :stop_details, :tool_calls, :usage, :model, :response_id)
#   content: native blocks unchanged; tool_calls: [{id:, name:, input:}] index into content
#   usage: {input:, cache_read:, cache_write:, output:}
```

**4.3.2 Interpreting a response**

| Response | Handling |
|---|---|
| `run_ruby` tool uses | Run each as a turn, in order; return all `tool_result` blocks in **one** user message (split results teach the model to stop calling in parallel) [docs: Claude docs, tool use]. After an abort, the remaining calls of that response are not run and get an error result saying so. |
| `finish` | Completion, valid only if every `run_ruby` of the same response committed `ok`; else an error result ("turn N failed; finish ignored") and the loop continues. |
| `finish!(answer)` in a snippet | Same as `finish` if and only if that turn commits `ok`. |
| `end_turn`, no tool use | A message to the person; state `WAITING_USER` until they reply. Not completion. |
| `max_tokens` cut | A truncated `tool_use` never runs; complete ones get an error result ("hit the output limit; not run; write it shorter"). A configured number in a row suspends the session. |
| `refusal`, unknown `stop_reason` | Record and suspend; tell the person (fallback models are core-later S7). |

The tool list is fixed to `run_ruby(code: String)` and `finish(answer: String)`; changing it invalidates the whole
cached prefix [docs: Claude docs, prompt caching]. External tools appear as Ruby APIs in the guest. `run_ruby`'s input
form (JSON tool argument or a code block in text) is measured in S3 (U14); until then it is the tool argument, which
keeps `tool_use_id` pairing and parallel calls.

**4.3.3 Transport and adapters (D-0003, D-0004)**

- One transport: `Net::HTTP` over TLS, JSON body, the response read as Server-Sent Events (`event:`/`data:` lines into
  complete events). **The transport never retries on its own and never follows redirects**: a 3xx response is the
  result the caller gets (the Anthropic adapter classifies it `:invalid`, not retried; a tool adapter returns it to
  the guest, 4.7) [inference].
- v1 has one adapter, the native **Anthropic Messages API**: it writes the request shape (system blocks, tools,
  messages, `cache_control`, `max_tokens`, `stream: true`) and assembles the stream into the JSON a non-streaming call
  returns, which is what is stored. The API key comes from the Vault at call time, only into the request header.
- Never the OpenAI compatibility layer for Claude: documented as not production-ready, no prompt caching, no thinking
  output, system messages hoisted to the top, `strict` ignored on tools [docs: Claude docs, OpenAI SDK compatibility].
- No SDK or multi-provider library in the core (section 12).
- The model is the person's choice, informed by S3 (U4 as amended by D-0003).

**4.3.4 Errors and retries.** Every call streams (no HTTP timeouts on long outputs; time to first token is measured).
A broken stream resends the whole request: nothing runs before the complete response is journaled. 429 honours
`retry-after`; overloaded and transient errors back off exponentially, up to a configured number of attempts, **each its
own `llm_request` record**; `:invalid` and `:auth` are not retried. Attempts exhausted: `suspended(llm_unavailable)`. A
token budget would be exceeded: no call, `suspended(budget)` (10.4). A crash after `llm_request` and before
`llm_response` resends the request after recovery (an LLM call is not an external effect; the possible double cost is
recorded); a durable `llm_response` is never fetched again. On restart the loop continues with the first `run_ruby` of
the last response that is neither committed nor aborted; a lost observation is re-rendered (8.3).

```ruby
class Rax::LLMLoop
  def step -> :continue | :finished | :waiting_user | :suspended
  def run(max_steps:) -> Rax::SessionSummary
end
```

### 4.4 Context assembly (v1)

The full assembler (breakpoint policy, TTL choice, lazy loading, compaction) is core-later S7. v1:

| Order | Block | Changes | Content | Breakpoint |
|---|---|---|---|---|
| 1 | tools | never | `run_ruby`, `finish` | - |
| 2 | system: conventions | per epoch | guest API (5.2), Symbol-key convention, `concurrently`, forbidden operations, output conventions, the fixed policy text of M4; no timestamps | - |
| 3 | system: index | per session | RBS signature and a short example of every tool method and capability type | BP1 |
| 4 | messages | append only | the person's request, assistant responses (native blocks), observations | BP2 (last message) |

Two breakpoints, placed at serialization (4.3.1), and the default 5-minute TTL are v1's placement [inference]; a prefix
shorter than the model's minimum cacheable length is silently not cached [docs: Claude docs, prompt caching], and S3
records `cache_read` per call.

**Observation format.** One `tool_result` per `run_ruby`. All metadata comes from journal values; guest values appear
only as content:

```
<turn n="5" status="ok" effects="2" k="q3Zk">
<value>[41, 4, "BUY MILK"]</value>
<stdout truncated="false">got: buy milk</stdout>
<world_diff>
+ todo : Array[3] of String = ["buy milk", ...]
</world_diff>
<effects>
1 github.get ok
2 chat.post denied rule=chat_needs_review comment="(sanitized)"
</effects>
<orphaned/>
</turn k="q3Zk">
```

In every guest-originated string (value, stdout, error, backtrace, previews, approver comments) `<` and `&` become
`&lt;` and `&amp;`, so `</stdout></turn><turn ...>` cannot forge a frame; tags carry a per-turn
`k = base64url(HMAC(K_digest, "obs:#{turn}:#{attempt}"))[0, 8]` (labels, 7.4), unguessable by the guest. The
observation is a pure function of journaled records, so it can be rendered again byte for byte (8.3). Strings render
raw (bounded), not via `inspect`. Dedup results, orphaned effects, denials (rule id, sanitized comment) and the reason
of an abort are listed. Every field and the whole observation are size-limited and marked when truncated.

**World view (v1).** Built by the guest inside the turn, under the turn's budget:

```json
{"locals":[{"name":"items","class":"Array","size":4,"preview":"[\"buy milk\", ...]","fp":"9c41e07d2a6b5f13"}],
 "globals":[{"name":"$seen","class":"Set","size":2,"preview":"#<Set>","fp":"..."}],
 "ivars":[{"name":"@cache","class":"Hash","size":1,"preview":"{\"a\" => 1}","fp":"..."}],
 "constants":[{"name":"Point","class":"Class","fp":"..."}],
 "methods":[{"name":"helper","arity":0}],
 "handles":[{"var":"repo","type":"Repo","label":"app"}]}
```

- **Roots**: the Binding's locals; globals and `Object` constants added since the driver started; instance variables
  and snippet-defined methods of `main`; capability proxies in locals. Sorted by name.
- **Safe printer**: calls no user-defined method; class, size, elements, members and instance variables come from
  `bind_call` of the core classes' own methods (`Kernel#class`, `Array#size`, `Hash#each_pair`, `Struct#to_a`,
  `Data#to_h`, `Kernel#instance_variables`).
  `preview` renders core types (String, Symbol, numbers, true/false/nil, Array, Hash, Set, Range) briefly, anything
  else as `#<ClassName>` [inference; unverified until S7].
- **`fp`**: 16 hex of SHA-256 over the printer's canonical traversal of the entry (core-type contents, Struct and Data
  members, other objects' instance variables; for a Class or Module its name, own constants and instance method names
  with arity), bounded by `fp_depth`, `fp_nodes` and `fp_bytes` (settings, `[ ]`, part of the epoch); cycles are cut by
  visit order. What lies beyond the bound, or outside what the traversal reaches, is residual (8.5: R1, R2).

The core validates the schema (C10), computes the canonical digest of the whole world view (every `fp` included) and
renders the difference to the previous turn as `world_diff` (a changed `fp` under an unchanged preview shows as
`~ name (content changed)`). An invalid world view shows as "unavailable" and its digest is still compared on replay.
A raw `inspect` of 8 locals was 735,038 characters against 621 for such a summary [measured: E14]. Richer entries
(element classes, sizes in bytes, opt-in user `inspect`) are core-later S2.

### 4.5 Intake (v1)

The core checks the snippet's byte size and computes `code_digest = HMAC(K_digest, "code:" + bytes)`
(`Rax::Keyed.code_digest`, 7.4); the guest never receives it.
**The core never loads Prism** (a test fixes this). A syntax error surfaces as `SyntaxError` from the guest's `eval`:
the turn is `raised`, commits with zero effects, and the observation carries Ruby's message; replay raises it again at
the same place. Code shape, predicted effects and Prism diagnostics are core-later S1.

### 4.6 Session controller

Owns the turn state machine (8.1) as `case/in` over (state, frame type); checks every frame (6.3); counts effects on the
host side; freezes and thaws the cgroup; directs abort (8.2) and recovery (8.3). Send uses `write_nonblock` +
`wait_writable` under the turn deadline.

```ruby
class Rax::SessionController
  def self.open(sid: nil, config:, journal:, supervisor:, broker:) -> SessionController
  def run_turn(code:, tool_use_id:) -> TurnOutcome   # commits or aborts
  def recover! -> Rax::RecoveryReport
end
# errors: Rax::ProtocolViolation, Rax::Divergence, Rax::JournalCorrupt, Rax::NeedsResolution
```

### 4.7 Effect broker (v1)

Per item: schema validation, resource resolution through the handle table, canonical form, `payload_mac` and
`idem_key`, policy, the prompt on `:ask`, intent and result records, the adapter call, response checks; during replay,
matching and recorded results.

```ruby
class Rax::EffectBroker
  def handle_batch(items:, ctx:) -> Array[EffectResult]           # live
  def replay(item:, recorded:) -> EffectResult                    # match, return recorded
  def resolve_pending!(journal:) -> Array[Rax::PendingResolution] # start-up; never an external effect
end
module Rax::Tool
  def self.manifest -> Rax::ToolManifest    # ToolManifest = Data.define(:name, :methods, :resource_kind, :destination)
  #   destination: from the adapter's configuration (scheme, host, port), nil if the adapter does no network I/O
  # MethodSpec = Data.define(:params_schema, :result_schema, :effect_class, :egress, :timeout_s,
  #                          :max_result_bytes, :untrusted_output, :rbs, :doc)
  #   effect_class: :recorded | :read | :write (7.7);  egress: :none | :third_party | :user_content
  def call(method, args, resource:, idem_key:, credentials:, deadline:) -> Object   # a JSON-able value
end
```

- Adapter exception: `:error` (`Rax::ToolError` in the guest). Denial: `:denied` (`Rax::ToolDenied`; the observation
  shows the rule id and sanitized comment). **Every adapter has a mandatory finite timeout**; a manifest without one,
  or without `effect_class` and `egress`, is refused at registration. An adapter's deadline is the smaller of its
  `timeout_s` and the turn's remaining effect time (10.1).
- No TOCTOU: the adapter receives the value rebuilt from the canonical JSON, never the guest's value re-read.
- Batch: the main thread journals the `effect_intent` of every allowed item (one fsync), starts one thread per item,
  joins them in `seq` order, journals each `effect_result` durably in `seq` order, then replies in batch order.
- Response checks: result schema, `max_result_bytes`, and a scan of results, errors and stdout for the Vault's
  credential fingerprints (plain, base64, hex, URL-encoded); a match is replaced and listed in `redactions`. Replay
  stays consistent because the guest saw the replaced value live too. Error texts carry no core paths or stacks.
- `:recorded` effects (clock, entropy, timer, capability lookup, `help`) are answered by the core itself and not gated
  by policy (4.8); their records are group-committed, not fsynced one by one (7.6). `entropy.bytes(n)` with `n` above
  its `max_result_bytes`, and `timer.sleep(n)` with `n` above the per-turn effect-time cap, fail schema validation
  (`:error`, no wait); a sleep longer than the turn's remaining effect time aborts the turn (`effect_time`, 10.1).
- A write whose adapter cannot tell whether the request took effect (a timeout or a lost connection after sending) is
  `:unknown`, not `:error`; `:error` means the effect surely did not happen. Adapters are trusted core code; this is
  part of their contract and of their tests.

**Host files.** An adapter that touches host files (the `repo` example of 5.2) works only beneath a root from its
configuration. Every path is resolved relative to that root with `openat2(2)` and
`RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS`; where `openat2` is unavailable, `realpath`, a prefix check against the root
and `O_NOFOLLOW` on every component. `..`, absolute paths and symlinks (final or parent) that leave the root fail as
`:error` before policy runs, so the default `:allow` for `:read` with `egress: :none` (4.8) never reaches a file
outside it. Registration refuses a root that contains `$RAX_HOME` or `$RAX_VAULT` or lies inside them. How the core
calls `openat2` from Ruby is [unverified] (S12).

**Egress (D-0006)** declares whether a request's arguments reach a third party outside the trust boundary (the core,
its host, the person). `:none`: no guest-derived byte leaves the host (an in-core store, the clock). `:third_party`:
guest-derived bytes (path, query, search terms, headers, body) reach a service whose operator sees them but does not
show them to others; **a network read carrying guest-derived bytes is at least `:third_party`**, since a URL can carry
data out. `:user_content`: the destination is a place others, possibly the attacker, can read or write (gists, public
wikis, shared repositories, chat channels, issue trackers).

- **Destinations come only from configuration**: a networked adapter connects through `Rax::Transport` opened on its
  manifest's `destination`, and a request names only path, query and body, so no guest argument chooses the host
  [inference]; adapter tests pass an absolute URL or another host as an argument and check the connection.
- **No redirects are followed**, by `Rax::Transport` or by any adapter: a 3xx is the adapter's result to the guest
  (status and `Location` as values), so an open redirect on a configured host cannot move the request, or its
  guest-derived bytes, to another host. Following a redirect with policy re-evaluating the new destination is part of
  core-later S5's egress library.
- **Registration refuses `egress: :none`** for any method of an adapter with a `destination` (v1 treats every argument
  as guest-derived), so with 4.8's defaults such methods ask unless a rule allows them.
- No egress library in v1: URL decomposition, resolver checks, redirect re-evaluation and SSRF defences are core-later
  S5, the proxy core-later S11.

### 4.8 Policy (v1)

Rules are a Ruby DSL file read at start; its version is the file's SHA-256. Evaluation is a pure function of request,
method spec and a read-only context; an exception in any rule makes the verdict `:deny`. Decisions are journaled and
never re-evaluated on replay.

1. One rule shape: `rule id, effect: :allow | :ask | :deny, match: {tool:, method:}, when: ->(req, ctx) { ... }`.
   `req` is the canonical request (`Rax::EffectRequest`, args rebuilt from canonical JSON). `ctx` is a frozen
   `Rax::PolicyContext = Data.define(:tool, :method, :resource_id, :effect_class, :egress, :destination, :turn, :seq,
   :effects_in_turn)`: the manifest's declarations and the core's own counters, nothing from the guest beyond the
   canonical request, no clock. Labels and approval history are not in v1 (core-later S4).
2. All matching rules are collected; **the strictest wins** (deny > ask > allow), independent of rule order.
3. No match: **`:ask` for every outward method** (`effect_class: :write`, or `egress` not `:none`); `:allow` for
   `:read` with `egress: :none`. `:recorded` effects (clock, entropy, timer, capability lookup, `help`) are
   core-internal and not gated.
4. `decision` records every matched rule id and the verdict.

```ruby
Rax::Policy.define do
  rule :notes_read,  effect: :allow, match: { tool: "notes",  method: "read" }   # :none; allowed by default anyway
  rule :issues_read, effect: :allow, match: { tool: "github", method: "get" },   # :third_party: the person's choice
                     when: ->(_req, ctx) { ctx.effects_in_turn < 20 }
  rule :chat_post,   effect: :ask,   match: { tool: "chat",   method: "post" }
  rule :no_delete,   effect: :deny,  match: { tool: "repo",   method: "delete" }
end
```

### 4.9 Approvals (v1: blocking prompt)

| Item | v1 |
|---|---|
| Where | The core's controlling terminal (`/dev/tty`). The guest cannot reach it: fd 0 is `/dev/null`, `--new-session`, and seccomp blocks `TIOCSTI`/`TIOCLINUX`. Whoever holds the terminal approves. Without a terminal every `:ask` is denied [inference]. |
| Flow | Freeze the guest; `approval_request{seq, payload_mac, idem_key}` (durable); prompt; block until a decision or `approval_timeout_s`; `approval_decision{..., verdict, by, comment_ref}` (durable); thaw. **A timeout denies; no batch approval** (U5). |
| Display | Control characters (C0, C1, ESC sequences incl. OSC 8/52), bidi controls (U+202A-U+202E, U+2066-U+2069) and zero-width characters shown as visible escapes; length, byte count and the start of `payload_mac` shown; long values page, never fold; tool, method, resource, `egress` and destination on their own lines. **Earlier journal records with the same `idem_key`** (an `unknown` or `error` result, `orphaned`, `needs_resolution`, `resolution`) are listed above the request, so the person knows a write may already have happened. |
| Terminal | **Every byte the core writes to the terminal goes through this sanitizer**: the LLM's `end_turn` text, `finish` answers, observations it echoes, status messages, prompts and the output of `rax resolve` (8.4), through one writer (`Rax::Terminal#write`, on `/dev/tty`); nothing else in the core writes to the terminal. At start the core points fd 2 at `$RAX_HOME/logs/<sid>.log` (0600), so `$stderr`, `Warning` output, uncaught-exception reports and C-level writes go to that file, never to the terminal. **Every approval prompt begins with a terminal reset** the core emits itself: SGR 0 (`ESC[0m`), scroll region reset (`ESC[r`), cursor visible (`ESC[?25h`), leave the alternate screen (`ESC[?1049l`). |
| Binding | The decision is bound to `payload_mac` and `idem_key`, for that one execution. |
| Restart | Approvals do not survive the process: recovery aborts a turn whose prompt was open (`core_crash`); the LLM may ask again, and the person is asked again. Parked turns are core-later S4. |

### 4.10 Journal and blob store

```ruby
class Rax::Journal
  def self.open(dir, sid:, anchor:) -> Journal       # flock, then verify!; nothing is appended before (7.2)
  def append(type, **fields)                          # durable with the next durable append
  def append_durable(type, **fields)                  # append + fsync + anchor update (7.3)
  def verify! -> true                                 # checksums, sequence numbers, anchor, blobs; tail_truncated (7.3)
  def committed_turns -> Enumerator[Rax::TurnRecord]  # without aborted or uncommitted attempts
  def find_done(idem_key) -> Rax::JournalEvent | nil  # an ok effect_result or resolution{executed} (7.7)
  def history(idem_key) -> Array[Rax::JournalEvent]   # every record with this idem_key (approval display, 4.9)
  def pending -> Array[Rax::JournalEvent]             # pending intents, open approvals, dangling attempts (7.7)
  def projection(:handles | :conversation)
end
class Rax::BlobStore
  def put(bytes) -> String   # name = Keyed.blob_name (7.4); temp, fsync, rename, dir fsync
  def get(name) -> String    # recomputes the name from the bytes; mismatch is JournalCorrupt
end
```

A failed write or fsync suspends the session at once (`suspended(storage)`) with no further external effect; a failed
fsync is never retried and taken as success, since Linux reports a writeback error once [docs: fsync(2)]; a failed
anchor write is a storage failure too. Integrity in v1 is ordering + per-record checksums + the anchor (D-0005,
D-0006); 7.2 states exactly what that detects.

### 4.11 Vault (v1)

Holds the per-session keys (`Rax::SessionKeys`: payload, idem, digest, handle, journal, blob, seed), the journal
anchors (7.2) and tool credentials, in files of mode 0600 owned by the core's user outside `sessions/`; nothing of it
reaches the guest except per-turn seeds derived from `K_seed` (8.5), which reveal nothing about the key.
`with_credential(name) { |secret| ... }` keeps values inside the block; `secret_fingerprints` feeds the echo scan. The
core runs with `RLIMIT_CORE=0` and `PR_SET_DUMPABLE=0`, keeps no secret in its environment, and spawns the sandbox with
an empty one (9.2). Secret buffers are **not** `mlock`ed in v1: a Ruby String's bytes can be copied or moved by the VM,
so they cannot be pinned reliably [inference]; swap remains a path to secrets, and mlock is core-later S11. Missing
credential: that request is `:error`; missing keys: the session does not open. `K_seed`
derives the per-turn seed; the `journal` and `blob` keys are generated but unused in v1 (journal HMAC and blob
encryption are core-later S3), which avoids a key-format change later [inference].

**v1 runs core and guest under one UID (T11), so the host must hold no credentials of value**: a sandbox escape gets
the user's rights and the Vault. Use provider and tool keys with spending limits made for RAX, on a machine or account
that holds nothing else worth stealing; dedicated UIDs are core-later S11.

### 4.12 Sandbox supervisor

```ruby
class Rax::Supervisor
  Profile = Data.define(:bundle, :guest_runtime, :limits, :seccomp, :scope)
  def spawn(profile:, epoch:) -> Rax::GuestHandle   # 9.2; no ready before the deadline: kill, retry, then suspend
  def freeze(guest); def thaw(guest)                # cgroup.freeze
  def kill(guest, reason:) -> Rax::ExitInfo         # cgroup.kill; SIGKILL to the process group as backup
  def cgroup_stats(guest) -> Hash                   # cpu.stat, memory.current/peak/events, pids.current/peak
  def host_preflight! -> Rax::HostReport            # 9.4
end
class Rax::GuestHandle
  def send_frame(hash, deadline:)                       # fd 3; write_nonblock + wait_writable; late = violation
  def recv_frame(deadline:) -> Hash | :timeout | :eof   # fd 4; bounded line length
end
```

The seccomp program is classic BPF built with `Array#pack` (97 instructions in the spike) [measured: E1].

---

## 5. Guest side and the agent's Ruby API

### 5.1 Guest parts

Every part can be rewritten by the snippet. That costs API quality, diagnostics and agreement with the journal
(detected as divergence), never authorization, secrets or the journal [inference].

| Part | Duty and mechanism | Evidence |
|---|---|---|
| Driver | Reads fd 3, writes fd 4 with `syswrite`; one non-blocking Fiber per turn; any yielded value other than `[:effect_batch, items]` is answered by resuming with `Rax::Unsupported`; frame writes inside `Thread.handle_interrupt(Object => :never)`. | [measured: E3, E19, E20] |
| Session runtime | `eval(code, binding, "turn-<n>.rb", 1)` in a Binding made by a dedicated top-level method `def __rax_session_binding = binding`. | a top-level binding leaked driver locals [measured: E4] |
| Agent API | `tools`, `caps`, `concurrently`, `help`, `world`, `finish!` as private methods of `Object` (module included). | [measured: E19] |
| Deterministic scheduler | 5.5. | [unverified]; a minimal spike scheduler crashed [measured: E20] |
| Effect layer | 5.8: `Fiber.yield` from the turn Fiber or a scheduler child, a mutex-guarded synchronous round trip anywhere else. | [measured: E11] |
| Capability proxies | 5.4. | a bare proxy broke `class`, `to_s`, `hash`, `is_a?`, `tap`, `frozen?`, `pp` [measured: E12] |
| Overrides | 5.6, 5.7 via `Module#prepend` and singleton methods. | - |
| Pins | 8.5: `Random.srand(turn_start.seed)` before each snippet; clock and entropy methods prepended to call the effect layer; an address-free default `inspect` and `to_s` prepended to `Kernel`. | E10 levels 1 and 2 [measured: E10]; v1 form [unverified] |
| World-view builder | 4.4: roots, safe printer, `fp`, using `bind_call`. | 621 characters for 8 locals in 4.4 ms [measured: E14]; `fp` cost [unverified] |
| Metrics | Deltas of `GC.stat(:total_allocated_objects)` and `GC.stat(:time)` in `turn_end` (reference only). | `ObjectSpace.count_objects` drops after GC [measured: E20]. |

At start the guest requires `json`, `time`, `set`, `did_you_mean` and `error_highlight`: under `--disable-gems` the
diagnostics modules were undefined until required and `Time.parse` needed `require "time"` [measured: E19]. These are
Ruby's own diagnostics; more is core-later S2. TracePoint is never used: enabling `:c_call` once left the process about
2.3 times slower after disabling it [measured: E9].

### 5.2 The agent's API (v1)

| Name | Meaning |
|---|---|
| `tools` | Namespace of registered tools (`BasicObject`): `tools.notes.read("todo")`. |
| `caps` | Capability lookup: `caps.repo("app")` is a `recorded` effect returning a proxy. |
| `concurrently { \|c\| c.async { ... } }` | Child Fibers whose effects are batched deterministically (5.5); returns values in `async` order. |
| `help(name = nil)` | Prints RBS signature and an example from the core's registry (a `recorded` effect); visible in the next observation. |
| `world` | `world.show` prints the full world view (4.4). |
| `finish!(answer)` | Declares completion; effective only if the turn commits `ok`. |

`ask_user`, nested `llm.complete`, `skills` and dialects are core-later S7, S7, S10 and S2.

**Value conventions.** A JSON object from a tool arrives as a Hash with Symbol keys (as `symbolize_names: true`). On the
wire, argument keys are strings; a Symbol value is `{"$sym": "name"}`, binary `{"$b64": "..."}`, a capability
`{"$cap": "<handle>"}`; floats are finite. The Symbol and binary round trip is [unverified] (S7).

In these examples `notes` is an in-core store and `repo` a host directory the core accesses beneath a configured root,
confined by `openat2` (4.7, host files; `egress: :none`); `github` and `chat` are networked adapters with configured
destinations (4.7).

```ruby
note  = tools.notes.read("todo")                 # turn 1: a :read, :none effect, allowed by default
items = note.lines.map(&:strip).reject(&:empty?)
```

```ruby
repo = caps.repo("app")                          # turn 2: a recorded lookup; a capability behaves like an object
puts repo                                        # => #<Repo app>   (answered locally)
readme = repo.read("README.md")                  # a :read, :none effect
repo.respond_to?(:write)                         # => false: the Repo type has no write method
```

```ruby
# github.get is :third_party (the path is guest-derived): each asks unless a rule allows it (4.8)
issues = concurrently { |c| [41, 42, 43].each { |n| c.async { tools.github.get("repos/acme/app/issues/#{n}") } } }
tools.chat.post(channel: "#dev", text: "#{issues.size} issues")   # :write, :user_content: suspends until approved
```

### 5.3 Evaluating a snippet

Line 1 of `turn-<n>.rb` is the snippet's first line. Backtraces keep only `turn-<n>.rb` frames. `SystemExit` and
`SyntaxError` are caught like any exception and make the turn `raised`; `exit!` kills the guest and aborts the turn. A
turn ending with `NoMemoryError` is reported like any exception, but the core aborts it (10.1).

### 5.4 Capabilities in Ruby

```ruby
module Rax
  module Cap; end
  LOCAL = %i[class inspect to_s nil? respond_to? methods hash eql? == equal? is_a? kind_of? instance_of?
             frozen? tap then pretty_print to_json].freeze
  def self.build_cap_class(type_name, methods)          # one class per capability type, from `hello`
    klass = Class.new(BasicObject) do
      methods.each_key do |m|
        define_method(m) { |*a, **kw| ::Rax::Effects.call(target: { handle: @__handle }, method: m, args: [a, kw]) }
      end
      define_method(:class)        { ::Rax::Cap.const_get(type_name) }
      define_method(:inspect)      { "#<#{type_name} #{@__label}>" }   # neither handle nor address
      define_method(:to_s)         { inspect }
      define_method(:pretty_print) { |q| q.text(inspect) }              # PP ignores a custom inspect otherwise
      define_method(:hash)         { @__handle.hash }
      define_method(:==)           { |o| ::Rax::Cap.same?(self, o) }    # eql? likewise
      define_method(:is_a?)        { |k| k == ::Rax::Cap.const_get(type_name) || k == ::BasicObject }  # kind_of?, instance_of? alike
      define_method(:nil?)         { false }
      define_method(:frozen?)      { true }
      define_method(:tap)          { |&b| b.call(self); self }          # then likewise
      define_method(:respond_to?)  { |n, _ = false| methods.key?(n.to_sym) || ::Rax::LOCAL.include?(n.to_sym) }
      define_method(:methods)      { |*| (methods.keys + ::Rax::LOCAL).uniq }  # the same set respond_to? answers
      define_method(:to_json)      { |*| ::JSON.generate({ "$cap" => @__handle }) }
      define_method(:method_missing) { |n, *| ::Rax::Cap.no_method!(type_name, n, methods.keys) }
    end
    Cap.const_set(type_name, klass)
  end
end
```

- `"#{x}"`, `puts x`, `{x => 1}`, `[x].uniq`, `x.tap {}`, `x.frozen?` and `pp x` work, and `pp x` prints no address.
  `x.is_a?(Object)` is false by specification; the prefix says so. Every name in `LOCAL` is defined on the class
  (`equal?` is `BasicObject`'s), and `x.methods` lists exactly the names for which `x.respond_to?` is true, each of
  them callable. `no_method!` explains that a proxy is not an ordinary object when the name is an `Object` method, and
  otherwise suggests names via `DidYouMean::SpellChecker`.
- **A handle is not proof of authority**: the core checks that it names a live grant of this session and resolves the
  resource from the handle table; a forged handle was rejected [measured: E12]. A snippet can enumerate its own proxies
  through `ObjectSpace`, so hiding handles means nothing within a session; what matters is that other sessions cannot
  guess them and the core decides every call.
- v1 hands out handles only: `caps.x(...)` returns a proxy for a grant the configuration or `session_open` made (7.5).
  Attenuation (`attenuate`, grant `parent`, `scope`, `expires_at`, singleton-class narrowing) is core-later S15.

### 5.5 Deterministic concurrency: the Fiber scheduler

Threads would make effect order depend on scheduling and diverge on replay; the scheduler gives concurrency with
Temporal's determinism by recorded order [docs: Temporal Ruby SDK]. Mechanism [inference, unverified]:

1. The driver installs `Rax::DeterministicScheduler` with `Fiber.set_scheduler`; turn Fibers are non-blocking.
2. `concurrently { |c| c.async { A }; c.async { B } }` gives children path ids in creation order (`"0.1"`, `"0.2"`,
   nested `"0.1.1"`).
3. Runnable children are resumed **in path-id order**, one at a time. A child calling an effect registers the request
   and suspends. When every child is suspended or finished, the requests sorted by path id leave as **one batch** from
   the turn Fiber: `Fiber.yield([:effect_batch, items])`.
4. The core decides each item, runs the allowed ones concurrently and returns results **in batch order**; `seq` follows
   request order and replay matches by `(turn, seq)`.
5. Children are resumed in path-id order; they switch only at effect points, so equal results give equal order.
6. If a child raised in a round, the others are not resumed after that round (issued effects have run) and
   `concurrently` re-raises the exception of the smallest path id.

| Hook | Handling |
|---|---|
| `kernel_sleep` | A `recorded` effect `timer.sleep(n)`: live the core waits (bounded by the effect-time cap, 4.7, 10.1); replay returns at once. |
| `block` / `unblock` | `Mutex`, `Queue`, `ConditionVariable` between children; FIFO wake-up. |
| `io_wait`, `io_read`, `io_write` | `Rax::Unsupported` (nothing to wait on); tmpfs file I/O bypasses the hooks. |
| `timeout_after` | Runs the block without a deadline and warns: an in-guest soft timeout cannot replay (10.2). |
| `blocking_operation_wait` | Runs inline. |

Requests beyond the batch limit go to the next batch in path-id order. Outside `concurrently`, an effect is a batch of
one. **Fallback** if S8's criteria fail: `concurrently` without a scheduler (an array of Procs whose first effects form
one batch), `sleep` stays a real sleep, and this document is revised.

### 5.6 Threads and processes

| Target | Policy | Why |
|---|---|---|
| `Thread.new`/`start`/`fork`, `Ractor.new` | `Rax::Unsupported` ("use `concurrently`") | Order would depend on scheduling. If bypassed, thread effects take the synchronous path and are serialized in scheduling order; replay in another order is divergence (fail-stop), and the frozen cgroup stops threads between turns (8.1). Untested [unverified]. |
| `Enumerator#next` | allowed; effects take the synchronous path | deterministic order [measured: E11] |
| `fork`, `system`, `spawn`, `exec`, backticks, `IO.popen` | `Rax::Forbidden` | 5.7 |
| C extensions | only those in the bundle (U13: standard library and selected pure-Ruby gems first; a C extension only when built for the epoch's Ruby, added individually) | a gem changes determinism and attack surface, so it is an epoch change |

### 5.7 Forbidden operations

Overrides are cooperative; the last column is the real enforcement.

| Operation | In the guest | Boundary |
|---|---|---|
| `system`, `spawn`, `exec`, backticks, `IO.popen`, `open("\|cmd")` | raise `Rax::Forbidden`, never a fake success | No `/bin/sh` (`spawn("sh")` ENOENT); Ruby itself can exec and its children see the same sandbox [measured: E2]. `syscall` reaches any syscall and tmpfs has no `noexec` [inference], so **the kernel boundary is seccomp plus namespaces**. |
| `fork` | `Rax::Forbidden` | NPROC 32 in the user namespace, TasksMax 64; a fork bomb stalled and the wall clock cut it [measured: E5]. |
| network | nothing | only `lo` and `tunl0`; outside ENETUNREACH, host loopback ECONNREFUSED [measured: E2]; seccomp allows only `AF_UNIX` (9.3) |
| host files | nothing | host paths absent, `/opt/ruby` EROFS [measured: E2]; `/` read-only (9.2) |
| `ObjectSpace`, `TracePoint`, `Ruby::Box`, finalizers, `#hash` values | nothing (warnings are core-later S1) | non-determinism they cause is caught as divergence |
| `Process.setrlimit` | can lower only | hard limits set at spawn or by the driver |
| `exit`, `abort` / `exit!` | turn `raised` / guest dies | EOF, abort, recovery, bounded by the abort limit |

Raising rather than only warning: a name-based gate has holes (`Kernel.eval`, `Object.const_get(:ObjectSpace)` passed
one [measured: E15]), but a fake success misleads the LLM; under ruby.wasm `system("id")` returned `true` without
running anything [measured: E21].

### 5.8 The effect layer

```ruby
module Rax::Effects
  @mutex = Thread::Mutex.new
  def self.call(target:, method:, args:)
    req = { target:, method:, args: Rax::Codec.encode(args) }
    reply =
      if (s = Rax::DeterministicScheduler.current_child) then s.await_effect(req)    # scheduler batches
      elsif Fiber.current.equal?(Rax::Driver.turn_fiber) then Fiber.yield([:effect_batch, [req]]).first
      else @mutex.synchronize { Rax::Driver.sync_roundtrip(req) }                     # Enumerator#next, rogue thread
      end
    case reply
    in { status: "ok", value: }      then Rax::Codec.decode(value)
    in { status: "denied", error: }  then raise Rax::ToolDenied, error
    in { status: "error", error: }   then raise Rax::ToolError, error
    in { status: "unknown", error: } then raise Rax::OutcomeUnknown, error
    end
  end
end
```

Suspending the turn Fiber keeps all frame I/O in the driver's one loop (the snippet's stack is not below it while an
approval is pending) and lets the scheduler form batches. To the LLM's code, waiting is an ordinary call with no
`await` [measured: E11]. One in-process suspension took 2.78 us; a sandboxed tool round trip 0.020-0.040 ms on the
guest side [measured: E11, E7].

---

## 6. Protocol (fd 3 / fd 4)

### 6.1 Channels and framing

| fd | Direction | Content |
|---|---|---|
| 0 | - | `/dev/null` via `in: File::NULL`; otherwise the core's stdin was inherited [measured: E18] |
| 3 / 4 | core to guest / guest to core | protocol frames |
| 1, 2 | guest to core | data only, never parsed; fake protocol lines there had no effect [measured: E3]. Each attempt's bytes are stored up to a limit (`stdout_ref`, `stderr_ref`; the rest is `truncated`) and **digested whole**: `stdout_digest`/`stderr_digest` = HMAC(K_digest, "out:" + every byte read on that fd from `turn_start` until the drain after `turn_end`), truncated bytes included |
| 8 | core to bwrap | bwrap arguments (`--args 8`): host paths vanish from `/proc/1/cmdline` [measured: E2]; bwrap closes the fd [measured: E18] |
| 9 | core to bwrap | seccomp BPF; afterwards the guest sees only fds 0-4 and Ruby's own eventfd/epoll [measured: E2] |

- One frame = one UTF-8 JSON object + `\n`. Maximum length is a setting (default 1 MiB); no newline within it is a
  violation.
- Checked **after parsing**: UTF-8 strings, finite floats, no duplicate keys, bounded integer digits and nesting depth.
  json 2.21.2 parsed `[1e400]` as `[Infinity]` and kept the last of duplicate keys silently [measured: E17], so
  `allow_nan: false` is not enough. A parser exception is a violation, never a crash.
- The guest writes with `syswrite`; the core's sends are bounded by the turn deadline, so a guest that stops reading
  fd 3 cannot block the core.
- **Output drain**: the driver flushes `$stdout` and `$stderr` before `turn_end`; on `turn_end` the core freezes the
  cgroup, then reads fd 1/2 until `EAGAIN`, so the attempt's output is complete and nothing more can be written. The
  same happens in replay. Output from a background thread racing the flush is a timing dependence and diverges
  (fail-stop), never passes silently.

### 6.2 Envelope and messages

```json
{"v":1,"t":"<type>","sid":"<uuid>","turn":5,"attempt":1,"nonce":"<base64url>","body":{...}}
```

`v` is the protocol major version (mismatch: refuse); `turn` and `attempt` are omitted outside a turn; `nonce` is 128
random bits per attempt.

| `t` | Direction | Body | State |
|---|---|---|---|
| `hello` | core to guest | `proto: "rax/1.0"`, `epoch_id`, `limits: {nproc}`, `cap_types: [{type, methods, rbs}]`, `tools: [display parts of manifests]`; **no handles** | after spawn |
| `ready` | guest to core | `proto`, `runtime: {ruby_version, ruby_platform, json_version, bundle_digest, guest_runtime_digest}` (each compared with the epoch descriptor, 7.8), `nproc: [soft, hard]` | after spawn |
| `turn_start` | core to guest | `code`, `seed` (8.5), `world_view: {limit_bytes, fp_depth, fp_nodes, fp_bytes}`; **identical live and in replay** (no mode field) | IDLE |
| `effect_request` | guest to core | `items: [{seq, path, target: {tool} \| {handle}, method, args}]`, `via: "fiber" \| "sync"` | RUNNING |
| `effect_result` | core to guest | `results: [{seq, status, value \| error}]` in batch order; no `source` | AWAITING_EFFECT |
| `turn_end` | guest to core | `status: "ok" \| "raised"`, `value_preview` (bounded), `error: {class, message, backtrace}`, `effects` (the guest's count), `outcome_hash`, `world_view` (4.4), `metrics`, `finish: {answer} \| null`; no output (the core captures fd 1/2 itself) | RUNNING |
| `shutdown` | core to guest | - | IDLE |

No heartbeat, ping or query: liveness comes from deadlines, `waitpid` and `cpu.stat`. The world view travels in
`turn_end`, so it is computed inside the turn under its budget. `rax/<major>.<minor>`: a different major is refused,
unknown fields are ignored; the protocol version is part of the epoch and independent of the journal schema version.

### 6.3 Core checks (each failure is a `ProtocolViolation`)

| # | Check | Status |
|---|---|---|
| P1 | `ready.runtime` equals the epoch descriptor's `bundle.ruby.version`, `bundle.ruby.platform`, `bundle.json_version`, `bundle.digest` and `guest_runtime_digest`; the driver computes the last as the tree digest of its own runtime directory (`/opt/rax/guest`) with the record format of `Rax::TreeDigest` (a guest can lie; P1 catches a wrong bundle or guest runtime, not an attacker) | [unverified] |
| C1 | length <= limit; valid JSON; post-parse checks; `v`; known `t` | length limit implemented in the spike, untested |
| C2 | the state accepts that `t` | `turn_end for turn 1 during turn 2` detected [measured: E3] |
| C3 | `sid`, `turn`, `attempt`, `nonce` are the current ones | turn mismatch detected [measured: E3]; rest [unverified] |
| C4 | `seq` continues from the core's own count, consecutively | `seq 7 expected 1` detected [measured: E3] |
| C5 | at most one open batch (lockstep) | [unverified] |
| C6 | target is a valid handle of this session or a registered tool; method in the manifest; args match the schema; batch size <= limit | forged handle rejected [measured: E12]; disallowed tools: 0 real calls [measured: E3] |
| C7 | `turn_end.effects` equals the core's count | `effects=0 but host saw 1` detected [measured: E3] |
| C8 | no `effect_request` between `turn_end` and the next `turn_start` | [unverified] |
| C9 | while frozen, the scope's `cpu.stat usage_usec` does not grow | [unverified] |
| C10 | `turn_end.world_view` matches the schema of 4.4 and its size | [unverified] |
| C11 | a send finishes before its deadline | [unverified] |

Live: abort (8.2). Replaying a committed turn: fail-stop. After a configured number of violations:
`suspended(violations)`.

### 6.4 Why a forged `turn_end` is harmless

A forged `turn_end` with the right turn number was accepted in the spike [measured: E3], and it cannot be prevented:
driver and snippet share the heap, so the nonce is readable through `ObjectSpace` [inference]. Safety rests instead on:
(1) `turn_end` carries no authority beyond values the snippet could return anyway; (2) the core counts effects and
their order (C4, C7); (3) no effects after `turn_end` (C8); (4) the cgroup is frozen right after `turn_end`, so
background threads cannot run across turns or race the next nonce (C9); (5) the nonce only separates stale frames of
other attempts; (6) replay always checks effect count, `outcome_hash`, the world-view digest and the output digests,
the last of which the guest cannot forge because the core computes them.

---

## 7. Journal and data model

### 7.1 Layout

```
$RAX_HOME/                              # owned by the core's user, 0700
  sessions/<sid>/lock                   # flock(LOCK_EX | LOCK_NB)
  sessions/<sid>/journal.jsonl          # the record of truth, append-only
  sessions/<sid>/blobs/<name>           # value bodies, 0600; name = Keyed.blob_name (7.4)
  epochs/<epoch_id>.json                # epoch descriptors
  bundles/<64 hex>/                     # epoch bundles (S1), read-only
  ro/<digest>/                          # staged bind sources with meaningless names (9.2)
  policy/<sha256>.rb                    # every policy version used
  logs/<sid>.log                        # the core's fd 2: $stderr, Warning, crash reports; 0600 (4.9)
$RAX_VAULT/                             # key files and credentials, 0600 (4.11)
$RAX_VAULT/anchors/<sid>                # {sid, n, sum} of the last durable line, 0600, written atomically (7.2)
```

### 7.2 Single writer, record format, what v1 detects

**Single writer and open order.** Opening a journal, by the core or by `rax resolve` (8.4), is always: (1)
`flock(LOCK_EX | LOCK_NB)` on the session's `lock` file, or fail; (2) `verify!` (7.3), which may truncate a damaged
last line beyond the anchor and journal `tail_truncated` as its only write; (3) only then any other append. The lock
is held for the life of the process and released by its death. Writer generations are core-later S3; multi-host leases
are out of scope.

```json
{"v":1,"n":42,"sid":"...","epoch":"ep_...","t":"effect_result","turn":5,"attempt":1,"seq":1,
 "at":"2026-12-16T10:00:00.123Z", "...":"type-specific fields", "sum":"sha256:..."}
```

`n` counts from 0 without gaps; `at` is the core's wall clock (recorded only, never given to the guest); `sum` is
`"sha256:" + hex(SHA-256(CanonicalJSON(record without sum)))`. A line is `CanonicalJSON.generate(record) + "\n"`. A line
is valid only if it parses, re-serializes to the same bytes, its `sum` matches and its `n` follows the previous one.

**Anchor (D-0006).** After each durable fsync (7.3) the core writes `{sid, n, sum}` of that line to
`$RAX_VAULT/anchors/<sid>` (mode 0600; temp file, fsync, rename, directory fsync) before its next step. The anchor is
created with `n = -1` before the journal. On open, a journal with no anchor, shorter than its anchor's `n`, or whose
line `n` has another `sum` is `JournalCorrupt` (fail-stop); lines up to the anchor's `n` are never truncated (7.3).

| Damage (by someone without the session keys) | v1 |
|---|---|
| bit rot, a torn write, an edit without recomputing `sum` | detected (checksum) |
| a middle line removed, duplicated or reordered | detected (`n`) |
| an edited value blob (snippet, request, result) | detected on read: blob names are HMACs of their content |
| an edited snippet or request digest in a record, `sum` recomputed | detected at replay: `code_digest` and `payload_mac` are keyed |
| the tail truncated at a line boundary (rollback of `sessions/` alone, e.g. from a backup) | detected: shorter than the anchor, or line `n` differs [unverified] |
| an edited record field (a result's `status`, a `*_ref` swapped for another valid blob), `sum` recomputed, at or before the anchor's line | detected only for the anchor's own line (its `sum`); elsewhere **not detected directly**, only if it changes a later effect, outcome, output or world view [measured: E6] |
| journal and anchor rolled back together (a backup of both, or anyone with the core's user's rights) | **not detected** |

The undetected rows are what core-later S3 (hash chain + HMAC + writer-generation anchor) closes. Against an attacker
running as the core's user nothing in the journal helps, since that user can read the keys and rewrite the anchor;
dedicated UIDs are core-later S11.

### 7.3 Write ordering and the torn last line

1. A blob: temp file, fsync, rename, fsync of the blob directory.
2. A record referencing a blob is appended only after step 1 finished for it.
3. A durable record (7.6) is appended, the journal fsynced and the anchor written (7.2) **before** the core's next
   step (adapter call, reply to the guest, LLM request, prompt).
4. Non-durable records are group-committed by the next durable fsync.
5. Creating the session directory, journal or blob directory fsyncs the parent directory.
6. **fsync or anchor-write failure**: `suspended(storage)` at once, never retried as success; resuming reopens the
   files and reruns `verify!`.

**Last-line rule** (applied by `verify!` at open, before any other append, 7.2). A last line **beyond the anchor's `n`**
without a newline, or with bad JSON, canonical form or checksum, or referencing a missing or misnamed blob, is treated
as never written: truncated, and `tail_truncated{n, bytes}` journaled durably. The same defects before the last line, or
in any line the anchor covers, are `JournalCorrupt` and fail-stop: a line whose fsync returned and was anchored must not
be lost.

Truncating a line beyond the anchor is safe because of norm 3 [inference]: nothing outside the core happened after a
line whose fsync and anchor write had not both finished. A lost `effect_result` leaves its `effect_intent`, so the
outcome becomes unknown (7.7), never silently re-run; a lost `turn_commit` leaves the turn uncommitted (aborted; no LLM
request can have followed); a lost `llm_response` resends the request. A crash between the journal fsync and the anchor
write leaves a valid line beyond the anchor; it is kept, and the anchor catches up with the next durable write.

### 7.4 Canonical form, keyed values, idempotency keys

`Rax::CanonicalJSON` (S1): keys sorted by UTF-8 bytes (not UTF-16 units), no whitespace, minimal escaping, numbers by
RFC 8785 (JCS) [docs: RFC 8785]; independent of Ruby and json versions.

The canonical request is `{cap_kind, resource_id, scope_digest, method, args}` (`Rax::EffectRequest`).
`resource_id` and `scope_digest` are the canonical resource (e.g. `repo:acme/app`) and the digest of the attenuation
scope (always `null` in v1; attenuation is core-later S15), resolved by the core from the handle table; handle strings
never enter it. A plain tool has
`cap_kind = resource_id = "tool:<name>"`, `scope_digest = null`. The same arguments to another resource of the same type
therefore give another `payload_mac` and `idem_key`.

| Value (`Rax::Keyed`) | Definition | Use |
|---|---|---|
| `payload_mac` | `HMAC-SHA256(K_payload, canonical)` | replay matching, approval binding |
| `idem_key` | `"ik_" + base64url(HMAC-SHA256(K_idem, "#{turn}:#{seq}:" + canonical))` | passed to external APIs; reveals no sid, turn or content |
| `code_digest` | `HMAC-SHA256(K_digest, "code:" + snippet bytes)` | snippet tamper detection |
| blob name | `HMAC-SHA256(K_digest, "blob:" + plaintext)` | content address |
| `stdout_digest`, `stderr_digest` | `HMAC-SHA256(K_digest, "out:" + bytes)` (6.1) | output comparison in replay |
| observation tag `k` | `HMAC-SHA256(K_digest, "obs:#{turn}:#{attempt}")`, first 8 base64url characters (4.4) | unforgeable tags |

Every use of `K_digest` starts its input with its own label, so a value of one kind never equals one of another (a
snippet stored as a blob has a blob name unlike its `code_digest`) [inference]. The labels were added in S2;
values computed by S1's unlabelled functions were never persisted.

Keys are per session, so low-entropy requests (`chat.post(text: "yes")`) cannot be brute-forced from the journal
without them. `idem_key` contains the logical turn, so the same request at the same position after an abort gets the
same key, a different request a different one.

### 7.5 Handle table

`cap_grant{grant_n, cap_kind, resource_id}` is a journal event; grants come from the configuration and follow
`session_open`, and v1 never revokes one (`cap_revoke` arrives with attenuation, core-later S15). A handle is
`HMAC(K_handle, grant_n)`, so the table is a projection and recovery re-issues identical handles without storing them.
`caps.x(...)` is a `recorded` effect; replay returns the recorded handle. The fields `scope`, `expires_at` and `parent`
arrive with attenuation (core-later S15).

### 7.6 Event types

| `t` | Main fields | Durable |
|---|---|---|
| `session_open` | `tenant` (single user, field kept: U12), `epoch` | yes |
| `cap_grant` | 7.5 | yes |
| `user_message` | `text_ref` (the person's task or reply) | yes |
| `llm_request` | `attempt`, `request_ref` (its blob name is the keyed digest of the request bytes), `model` (before sending) | yes |
| `llm_response` | `response_ref` (native JSON), `stop_reason`, `usage`, `model`, `ttft_ms` | yes |
| `turn_begin` | `turn`, `attempt`, `tool_use_id`, `code_ref`, `code_digest` (before `turn_start`) | yes |
| `effect_req` | `seq`, `path`, `target`, `method`, `resource`, `payload_ref` (none if denied), `payload_mac`, `idem_key`, `effect_class`, `egress` | no |
| `decision` | `seq`, `verdict`, `matched_rules`, `policy_version` | no |
| `approval_request` / `approval_decision` | `seq`, `payload_mac`, `idem_key` / + `verdict`, `by`, `comment_ref` | yes / yes |
| `effect_intent` | `seq`, `idem_key` (just before the adapter) | yes¹ |
| `effect_result` | `seq`, `idem_key`, `status`, `value_ref`, `error_ref`, `source`, `redactions` | yes¹ |
| `orphaned` | `seq`, `idem_key`, `class`, `state: not_executed \| unknown` (recovery, 7.7) | yes |
| `turn_end` | `turn`, `attempt`, `status`, `effects` (the core's count), `outcome_hash`, `world_view_digest`, `world_view_ref`, `value_preview_ref`, `stdout_ref`, `stderr_ref`, `stdout_digest`, `stderr_digest`, `metrics`, `finish` | no |
| `turn_commit` | `turn`, `attempt`, `cpu_usec`, `wall_ms` (the turn wall clock of 8.1) | yes |
| `observation` | `tool_use_id`, `content_ref` (made durable by the next `llm_request`) | no |
| `abort` | `turn`, `attempt`, `reason` (incl. `core_crash`), `exit`, `cgroup`, `committed_effects`, `in_flight` | yes |
| `recovered` | `replayed_turns`, `real_effects: 0`, `duration_ms` | yes |
| `fail_stop` | `kind: divergence \| journal_corrupt`, `detail_ref` | yes |
| `needs_resolution` / `resolution` | `seq`, `idem_key`, `class` / `seq`, `idem_key`, `outcome: executed \| not_executed`, `by` (written by the `rax resolve` CLI with the turn, attempt and seq of the open `needs_resolution`, 8.4) | yes |
| `suspended` / `resumed` | `reason` / `by` | yes |
| `tail_truncated` | `n`, `bytes` | yes |

¹ For `recorded` effects (clock, entropy, timer, capability lookup, `help`) these records are group-committed by the
next durable record instead: nothing outside happens, and a crash before `turn_commit` discards the turn anyway.

Large or sensitive values live in blobs and the journal holds `*_ref` (a 1000-turn journal reached 2.18 MB with values
inline [measured: E5]). Every free-form string (`error`, `reason`, `comment`, divergence detail) is a blob; divergence
messages name turn, seq, field path and digests, never values (the spike printed arguments [measured: E6]).

### 7.7 Effect classes, dedup, unknown outcomes

Declared per method; three classes in v1 (the five-class crash-point matrix is core-later S5):

| Class | Examples | Retry at the same position after an abort | Intent without result at recovery |
|---|---|---|---|
| `recorded` (no external action, non-deterministic value) | `clock.*`, `entropy.*`, `timer.sleep`, `caps.*`, `help` | fetched anew | `orphaned(not_executed)` |
| `read` (reads the outside) | `notes.read`, `github.get` | fetched anew | `orphaned(unknown)` |
| `write` (changes the outside) | `chat.post`, `repo.write` | a recorded `ok`, or a `resolution{executed}`, with the same `idem_key` is returned (`source: dedup`; after a resolution the value is `nil`); otherwise the live path (policy, approval showing the earlier records, 4.9) | **`needs_resolution`**: the person decides |

**Pending, precisely.** Records are matched by (turn, attempt, seq). An `effect_intent` is **pending** iff no
`effect_result`, `orphaned` or `resolution` exists for it; an `approval_request` is **open** iff no `approval_decision`
exists for it and no `abort` for its attempt; an attempt is **dangling** iff its `turn_begin` has neither `turn_commit`
nor `abort`; a `needs_resolution` is **open** iff no `resolution` exists for it. Recovery appends, once each: `orphaned`
for a pending `recorded` or `read` intent; `needs_resolution` for a pending `write` intent without an open
`needs_resolution`; `abort{core_crash}` for a dangling attempt (an open approval's attempt is dangling). Each record
answers what it was written for, so recovering the same journal again appends nothing new: a write still unresolved
makes the core exit again without a second `needs_resolution` [inference].

Replay always returns recorded values. **Recovery never causes an external effect**: it only records `orphaned` or
`needs_resolution`; re-execution happens only when the LLM issues the request again, through the live path. Only `ok`
results and `resolution{executed}` are deduplicated (`error`, `denied`, `unknown` go through policy and approval
again), and the observation says when a result was deduplicated. Every write adapter receives `idem_key` and passes it
on where the API accepts one.

**What v1 promises for `write` effects** [inference]: (a) no adapter call for an `idem_key` whose journal holds an
`ok` result or `resolution{executed}`; (b) no re-run of an `idem_key` with an unknown outcome (an `unknown` result, or
an intent without a result) without the person: recovery stops for a `resolution`, and a re-issued request goes through
approval showing the earlier records. **Assumed**: storage honours fsync; the durable prefix is neither edited nor
rolled back together with its anchor (7.2), i.e. nobody else holds the core's user's rights; one core per session
(flock on a local file system); adapters report `:error` only when the effect surely did not happen (4.7). **Not
covered**: a new request in a later turn (another `idem_key`: the LLM chose to act again), retries inside the external
service, APIs that ignore idempotency keys.

### 7.8 Epochs

```json
{"epoch_id":"ep_<first 16 hex of sha256>",
 "bundle":{"digest":"sha256:...","ruby":{"version":"4.0.7","platform":"x86_64-linux","prefix_digest":"sha256:..."},
           "gems_lock_digest":"sha256:...","prism_version":"...","json_version":"..."},
 "guest_runtime_digest":"sha256:...","helper_runtime_digest":"sha256:...","protocol":"rax/1.0",
 "sandbox_profile_digest":"sha256:...","tool_manifest_digest":"sha256:..."}
```

- A change to the bundle, guest runtime, protocol, sandbox profile (including the replay-relevant budgets: wall clock,
  CPU, memory, tasks, tmpfs sizes) or tool manifests is a new epoch; lowering a budget can make replay abort.
- v1 has no helper; `helper_runtime_digest` (part of the S1 descriptor) is the tree digest of an empty directory until
  core-later S1 [inference].
- The pins and the safe printer are guest runtime (`guest_runtime_digest`), the seed's derivation is protocol; the bounds
  (`limit_bytes`, `fp_depth`, `fp_nodes`, `fp_bytes`) belong to the sandbox profile. Changing either is a new epoch,
  since it changes what replay compares.
- Replay uses the recording epoch's bundle, so bundles are kept as long as journals. The core's own Ruby is not part of
  an epoch (it computes nothing version-dependent). Policy versions do not affect replay.
- In v1 a session stays in its creation epoch (`session_open.epoch`); moving it (shadow replay, an `epoch_begin` record)
  is core-later S12.

### 7.9 Retention

Journals and blobs are kept indefinitely, readable only by the core's operator, until the person sets a period (U9).
v1 blobs are plaintext with mode 0600 (D-0005); encryption and crypto-shredding are core-later S3. Deleting a session
deletes its directory and key file.

---

## 8. Execution and replay semantics

### 8.1 Turn state machine

```
STARTING -> IDLE* -(intake ok, thaw)-> RUNNING -(effect_request)-> AWAITING_EFFECT -(:ask)-> AWAITING_APPROVAL*
                ^                        |  ^------(effect_result)-------+  ^------------(decision)-----+
                |                        |(turn_end, checks ok)
                +------- COMMITTING (freeze, drain fd 1/2, turn_end, turn_commit)
any state -(budget / ProtocolViolation / EOF / guest death)-> ABORTING -> RECOVERING -(ok)-> IDLE*
RECOVERING -(divergence in a committed turn / corrupt journal)-> FAIL_STOPPED
RECOVERING -(write with unknown outcome)-> NEEDS_RESOLUTION: journal needs_resolution, the core exits
    (`rax resolve` appends resolution to the stopped session; a restarted core enters RECOVERING again)
IDLE* -(text-only LLM answer)-> WAITING_USER* -(the person replies)-> IDLE*;   IDLE* -(shutdown)-> CLOSED
any -(violation limit, abort limit, budget, storage failure)-> SUSPENDED        (* = cgroup frozen)
```

| State | Turn wall clock | Effect time | CPU (`cpu.stat`) | cgroup |
|---|---|---|---|---|
| RUNNING | counts | - | counts | thawed |
| AWAITING_EFFECT | not counted | counts (per-effect deadline and per-turn cap, 10.1) | counts (incl. the guest's background work) | thawed |
| AWAITING_APPROVAL | not counted | not counted (`approval_timeout_s`) | - | **frozen**, thawed just before replying |
| IDLE, WAITING_USER | - | - | - | **frozen**, thawed just before `turn_start` |

The turn wall clock therefore measures the guest's own work, so a slow adapter or approval never aborts a turn that is
within its CPU and effect-time budgets [inference].

Freezing stops snippet-started threads and children from running between turns. Whether a user systemd scope can be
frozen, and at what latency, is [unverified] (S6); if not, C9 detects CPU use while IDLE and aborts. AWAITING_EFFECT is
not frozen: it would add latency to every effect for little gain.

Outcomes: `ok` commits; `raised` (any exception, incl. `SyntaxError`, `ToolDenied`, `ToolError`, `OutcomeUnknown`)
**commits**, keeping state changed before the exception [measured: E4], and `outcome_hash` covers the exception class
and message so replay must raise identically; `aborted` never commits. A `turn_end` whose exception is `NoMemoryError`
is aborted (reason `memory`), never committed: `RLIMIT_DATA` is a budget, and a budget cutoff is an abort (D-0001).

### 8.2 Abort

Causes: turn wall clock, turn CPU, effect-time cap, `RLIMIT_CPU` SIGKILL, OOM kill, `NoMemoryError` (8.1), SIGXFSZ,
tmpfs full, protocol violation, EOF, `exit!`, per-turn effect, denial or byte limits.

1. **A running effect is awaited until it finishes or hits its finite adapter timeout, and its `effect_result` is
   journaled**, with the guest frozen; so a live core never leaves an intent without a result.
2. `cgroup.kill` on the scope; SIGKILL to the process group as backup (with `--new-session` it reaches only bwrap).
   bwrap's death ends the pid namespace; no process remained [measured: E5].
3. Collect `Process::Status`, `memory.events`, tmpfs usage; attribute the reason (10.3).
4. Journal `abort{turn, attempt, reason, exit, cgroup, committed_effects, in_flight}` (durable).
5. Recover (8.3), unless the per-turn or per-session abort limit is reached: then `suspended(abort_limit)` (each abort
   replays every committed turn, so the limit stops amplification).
6. The next LLM input states the reason and the **orphaned effects** (acted outside, turn discarded) as metadata only:
   tool, method, status, short `idem_key`, never values. In the spike an aborted turn's effect really ran and replay
   discarded it [measured: E5].
7. The same request re-issued at the same position gets the same `idem_key` (7.7).

### 8.3 Recovery

```ruby
def recover!
  # Journal.open already took the flock and ran verify! (7.2); a failure there fail-stops before any append
  pend = @broker.resolve_pending!(journal: @journal)  # 7.7: orphaned / needs_resolution, once each; no external effect
  write_core_crash_aborts!(pend)                      # abort{core_crash} for dangling attempts, open prompts included
  raise NeedsResolution if pend.any?(&:needs_person?) # an open needs_resolution: the core exits (8.4)
  guest = @supervisor.spawn(profile: profile_for(@journal.current_epoch), epoch: @journal.current_epoch)
  check_ready!(guest)                                 # P1
  @journal.committed_turns.each do |rec|
    deadline = replay_deadline(rec)                   # recorded CPU and wall time x margin
    guest.send_frame(turn_start_frame(rec, nonce: fresh_nonce), deadline:)   # same shape and seed as live
    expected = rec.effects.each
    te = loop do
      f = expect_frame(guest, %w[effect_request turn_end], deadline:)
      break f if f[:t] == "turn_end"
      f[:body][:items].each do |item|
        eff = expected.next rescue raise(Divergence.new(rec.turn, item[:seq], :extra_effect))
        raise Divergence.new(rec.turn, eff.seq, :seq) unless item[:seq] == eff.seq
        norm = @broker.canonicalize(item, handles: @journal.projection(:handles))
        raise Divergence.new(rec.turn, eff.seq, :request) unless norm.payload_mac == eff.payload_mac
      end
      guest.send_frame(recorded_results_frame(rec, f), deadline:)
    end
    raise Divergence.new(rec.turn, nil, :missing_effect) unless (expected.peek rescue nil).nil?
    raise Divergence.new(rec.turn, nil, :effect_count)   unless te[:body][:effects] == rec.effects.size
    raise Divergence.new(rec.turn, nil, :outcome)        unless te[:body][:outcome_hash] == rec.outcome_hash
    raise Divergence.new(rec.turn, nil, :world_view)     unless world_view_digest(te) == rec.world_view_digest
    @supervisor.freeze(guest)                         # then drain fd 1/2 (6.1)
    raise Divergence.new(rec.turn, nil, :output)         unless drain_output_digests(guest) == rec.output_digests
    @supervisor.thaw(guest)
  end
  @supervisor.freeze(guest)
  rerender_lost_observations!                         # from journaled records only (4.4)
  @journal.append_durable("recovered", replayed_turns: n, real_effects: 0, duration_ms: ms)
  guest
rescue Divergence, JournalCorrupt => e
  @supervisor.kill(guest, reason: :fail_stop) if guest
  @journal.append_durable("fail_stop", kind: e.kind, detail_ref: put_blob(e.detail))   # no values
  raise
end
```

- No adapter is ever called in replay; every spike case made 0 real tool calls [measured: E5, E6]. `recorded` effects
  (clock, entropy) are answered from the journal like any other.
- **Lost observations**: a committed turn without an `observation` record gets one rendered again from the journal
  (`turn_end` and its blobs, the effect, decision and `orphaned` records, the previous committed turn's world view) with
  the same renderer and keyed `k`. The record is durable only with the next `llm_request`, so the lost one was never
  sent.
- A replayed turn's deadline is its recorded CPU and wall time times a margin, not the live budget. A replay abort
  retries recovery once, then `suspended(replay_failed)` [inference].
- The state hash after recovery matched in all 6 spike budget cases [measured: E5]. Replay of 10/100/1000 light turns
  took 0.6/8.8/87.7 ms (75.2/80.3/160.1 ms with start) [measured: E5]; recovery grows with the committed turns'
  computation and is bounded by the session CPU budget (10.1). Re-basing long sessions is core-later S13.

### 8.4 Divergence, fail-stop, needs resolution

| Divergence | Detected by | Status |
|---|---|---|
| record edited without fixing `sum` | `verify!` | the spike's chain equivalent fail-stopped [measured: E6] |
| snippet edited | keyed `code_digest`, blob name | plain code hash fail-stopped [measured: E6]; keyed [unverified] |
| arguments changed; effects added, removed or reordered | request matching, effect count | all fail-stopped, 0 real calls [measured: E6] |
| same request to another resource of the same type | `resource_id` in the canonical form | [unverified] |
| result changed without effect changes | `outcome_hash` | fail-stopped [measured: E6] |
| output changed (`puts` of a value nothing else shows) | `stdout_digest`, `stderr_digest` computed by the core | [unverified] |
| **state change in neither effects, result nor output**, in a root (`@token = compute; nil`, a nested element changed) | world-view digest (every `fp`, to the traversal bound) | [unverified]; beyond the bound: residual (8.5) |
| `rand`, `Time.now`, `Process.clock_gettime`, `SecureRandom`, `Random.urandom` | pinned (8.5): replay gets the same seed and the journaled values, so it matches | [unverified] in v1's form; seed and clock effect in E10 [measured: E10] |
| a snippet undoes a pin, or uses another unpinned source | request mismatch, `outcome_hash`, output or world-view digests | unpinned `Random.urandom` fail-stopped [measured: E6]; otherwise detected or residual (8.5) |
| journal tail rolled back without its anchor | `verify!` against the anchor (7.2) | [unverified] |
| pure code change, same effects, outcome, output and world view | not detected, by design | replay OK [measured: E6] |

**Fail-stop** (committed-turn divergence, corrupt journal): no new external effect; the person may read the journal or
copy data from the matching prefix into a new session by hand. **Needs resolution** (unknown write outcome): the state
is sound. The core journals `needs_resolution` (durable), says on the terminal which `idem_key`, tool and method are
open, and **exits**, releasing the flock it otherwise holds for life (4.2). The person checks the outside world and runs
`rax resolve <sid> <idem_key> executed|not_executed` against the stopped session: the CLI opens the journal as 7.2
states (flock, `verify!`, then appends), accepts only an `idem_key` with exactly one open `needs_resolution`, appends
`resolution{seq, idem_key, outcome, by}` for it durably with its anchor update, prints only through the sanitizing
writer (4.9), and exits. Restarting the core recovers;
the observation tells the LLM, and an `executed` resolution dedups a re-issued request (7.7).

### 8.5 Pins, non-determinism and the residual of G3

v1's pins are the minimal form of D-0006 plus an address-free default `inspect`: v1 compares output digests, and the
heap addresses Ruby's default `inspect` and `to_s` print would make every recovery of a turn that prints an ordinary
object fail-stop. A deterministic `String#hash` is core-later S2.

| Source | v1 |
|---|---|
| `rand`, `Kernel#rand`, `Random.rand`, `Array#sample`/`shuffle` without `random:`, `Random.new` without a seed | **per-turn seed**: `turn_start.seed = HMAC(K_seed, "turn:#{turn}")` (logical turn, so every attempt and every replay of a turn gets the same seed); the driver calls `Random.srand(seed)` before the snippet, and `Random.new` without an argument is seeded from the seeded default generator |
| `Time.now`, `Time.new` without arguments | `recorded` effect `clock.now`: the core's wall clock live, the journaled value in replay |
| `Process.clock_gettime(id, unit)` | `recorded` effect `clock.gettime`: the core's clock of that id; CPU-time ids are answered from the scope's `cpu.stat` (coarser than the kernel's per-thread value) [inference] |
| `SecureRandom`, `Random.urandom`, `Random.new_seed` | `recorded` effect `entropy.bytes(n)`; the driver overrides the methods `SecureRandom` draws bytes from (which ones is [unverified], S8) |
| default `Kernel#inspect` and `Kernel#to_s` (heap address in `#<Foo:0x...>`) | a module prepended to `Kernel` returns Ruby's default text with the `:0x<hex>` part removed (`#<Foo @a=1>`, `#<Foo>`); a class's own `inspect`/`to_s` still wins. `p`, `puts`, interpolation and `pp` (which uses `inspect` once its owner is not `Kernel`) print no address [inference] |
| `sleep`, waits between children, concurrent effect order | fixed by the scheduler (5.5) |
| `Process.pid` | always 2 in the pid namespace [measured: E4] |
| ENV, hostname, locale | fixed: HOME/PATH/LANG/PWD only, hostname `sandbox` [measured: E1] |
| `object_id` | matched when allocation order matched [measured: E10] |
| exception wording | fixed by the epoch's Ruby |
| examples, not a complete list: `String#hash`, `Symbol#hash`, addresses printed by core classes' own `inspect` (anonymous classes and modules, `Proc`, `Thread`, `Fiber`), `Process.times`, `GC.stat`, GC and finalizer timing, a `NoMemoryError` the snippet rescues, file timestamps, `/proc` values, `Dir.mktmpdir` names, threads that bypass 5.6 | not pinned; detected when they reach an effect request, the outcome, the output or the world view within its bound, otherwise residual (R4) |

Pins are cooperative guest code: a snippet can undo them, which only turns its values unpinned. Clock and entropy calls
are effects (each counts against the per-turn effect limit, 10.1); the driver itself never calls a pinned method.
Without pins, 3 of 3 replays of a turn mix (`Time.now`, `rand`, `object_id`, `#hash` ordering, `Process.pid`) gave a
different state hash; with all pins (seed, clock, `Process.pid`, address-free default `inspect`, a deterministic
`String#hash`), 3 of 3 matched [measured: E10]. Whether
v1's subset suffices for real snippets is what S3's replay count measures.

**What G3 covers.** Each committed turn is replayed with the same code, seed and recorded results, and checked on its
effect requests, effect count, outcome, the core's stdout/stderr digests and the world-view digest with every `fp`. Any
difference fail-stops. **The residual**, where the recovered state can differ without divergence:

| # | Residual | What happens |
|---|---|---|
| R1 | State beyond the traversal bound (`fp_depth`, `fp_nodes`, `fp_bytes`) | Replay succeeds with that part different. It surfaces only when a later turn's effects, outcome, output or world view depend on it: replaying that committed turn fail-stops; a live turn just sees the recovered value. |
| R2 | Anything the printer's traversal does not reach (4.4): class variables and the instance variables of classes and modules; values captured in closures; method bodies (methods are compared by name and arity); methods added to pre-existing classes; reassigned pre-existing globals; objects reachable only through `ObjectSpace`; C-internal state of core types the printer does not render, e.g. `Time`, a `StringIO` position, `Random` instances, an `Enumerator` position, a Hash's `default_proc` or `compare_by_identity` | As R1. Method bodies come from snippet code, which `code_digest` checks; only methods built from non-deterministic strings or closures can differ. |
| R3 | tmpfs file contents (`/tmp`, `/home/agent`, `/dev/shm`) | Replay recreates the files by running the same code; a file whose content came from an unpinned source differs silently until it is read into a compared value (then as R1). |
| R4 | Any unpinned source (the table above lists examples) whose value stays inside R1-R3 | As R1. |
| R5 | Journal tampering the checksums and anchor cannot see (7.2): a record field edited with `sum` recomputed, or journal and anchor rolled back together | Replay follows the edited journal; detected only if it changes a compared value. Closed by core-later S3 and S11. |
| R6 | A snippet that rewrites the driver, the pins or the safe printer (all guest code, 6.4) so the world view hides state | As R1; it hides only its own session's state from replay, never gains authority. |

Everything outside R1-R6 either matches or fail-stops; S10's corpus checks that claim (13).

---

## 9. Security model

### 9.1 Threat model

The attacker controls the LLM's output (directly or through injection), hence the snippet and the whole guest process,
plus tool responses, documents, and the values shown on the approval prompt. Assumed not controlled: the core process,
the kernel (its bugs are residual risk), the Vault files, the approver.

| # | Threat | v1 mitigation |
|---|---|---|
| T1 | the snippet reaches host files, environment, processes, network | the sandbox (9.2): empty environment, `--args` fd, fd 0 `/dev/null`, read-only `/` [measured: E2, E18] |
| T2 | kernel attack surface (nested userns, mount ns, keyctl, bpf, io_uring, module autoload, ioctl) | seccomp denylist + argument filters + ENOSYS (9.3), `--disable-userns`, `--cap-drop ALL`, NoNewPrivs, preflight [measured: E2] |
| T3 | the guest reads secrets | secrets only in the Vault; bwrap spawned with `unsetenv_others` [measured: E2] |
| T4 | protocol forgery | checks 6.3, the properties of 6.4, freezing; authority only from the handle table and policy [measured: E3] |
| T5 | exfiltration through allowed effects (data in a URL path or query, a post to a place the attacker reads) | `egress` defined per method (4.7): a network request carrying guest-derived bytes is at least `:third_party` and asks by default, so data leaves only through a rule the person wrote or an approval; labels and information flow are core-later S4, S9 [unverified] |
| T6 | injection through tool output; forged observation frames | escaping and per-turn tags (4.4); M1-M4 (9.5) [unverified] |
| T7 | confused deputy | handles bound to the session, resource identity in the canonical form, the canonical value executed [measured: E12]; no SSRF layer in v1: destinations come only from adapter configuration and the transport is opened on them (4.7) |
| T8 | resource exhaustion | section 10 [measured: E5] |
| T9 | journal tampering | checksums, keyed digests and blob names, the anchor outside `sessions/`, file modes; gaps listed in 7.2 |
| T10 | attacks on the core through frames | length limit, JSON only, post-parse checks, no `Marshal.load`, parser exceptions are violations [measured: E17] |
| T11 | same-UID residue (an escape gets the user's rights and the Vault; `/proc/<pid>/root` exposes guest tmpfs) | v1 runs core and guest under one UID (development), so **the host holds no credentials of value** (4.11). **Production requires dedicated UIDs** (U1: the core as a dedicated user, guests under subuids, one per session where the range allows): core-later S11 [measured: E1; docs: Yama] |
| T12 | disabling in-guest guards | safety never depends on them [measured: E8, E9, E13] |
| T13 | spoofed approval prompts; escape sequences in LLM or tool text that hide, move or rewrite a later prompt | every terminal write sanitized, a terminal reset at the start of every prompt, earlier records of the `idem_key` shown, binding, no guest terminal (4.9) [unverified] |
| T14 | host information leaks (`mountinfo`, `loadavg`) | staged bind sources with meaningless names [measured: E18] |
| T15 | a host-file adapter led outside its directory (`..`, absolute paths, symlinks, symlinked parents) to the Vault, `$RAX_HOME` or the user's files, with reads allowed by default | paths resolved beneath a configured root with `openat2(RESOLVE_BENEATH \| RESOLVE_NO_SYMLINKS)` or the per-component fallback; a root containing `$RAX_HOME` or `$RAX_VAULT` refused at registration (4.7) [unverified] |

### 9.2 Sandbox configuration (hardened)

```
Process.spawn({ "XDG_RUNTIME_DIR" => ..., "DBUS_SESSION_BUS_ADDRESS" => ... },   # only what systemd-run needs
  "systemd-run", "--user", "--scope", "--quiet", "--unit", "rax-<sid>",
  "-p", "MemoryMax=512M", "-p", "MemorySwapMax=0", "-p", "TasksMax=64", "-p", "CPUQuota=<setting>",
  "--", "bwrap", "--args", "8", "/opt/ruby/bin/ruby", "--disable-gems", "-I", "/opt/rax/gems/...", "/opt/rax/guest/driver.rb",
  unsetenv_others: true, pgroup: true, in: File::NULL, close_others: true,
  rlimit_data: 1 << 30, rlimit_cpu: CPU_LIFETIME, rlimit_nofile: 64, rlimit_fsize: 16 << 20, rlimit_core: 0,
  3 => to_guest_r, 4 => from_guest_w, 1 => out_w, 2 => err_w, 8 => args_r, 9 => seccomp_r)

# fd 8, NUL-separated:
--unshare-all --unshare-user --disable-userns --die-with-parent --new-session --cap-drop ALL
--clearenv --setenv HOME /home/agent --setenv PATH /opt/ruby/bin --setenv LANG C.UTF-8 --hostname sandbox
--ro-bind $RAX_HOME/ro/<bundle-digest>/ruby /opt/ruby   --ro-bind $RAX_HOME/ro/<bundle-digest>/gems /opt/rax/gems
--ro-bind <lib> <lib> (from ldd; 7 in the spike)         --ro-bind $RAX_HOME/ro/<guest-digest> /opt/rax/guest
--proc /proc --dev /dev --size 64MiB --tmpfs /tmp --size 64MiB --tmpfs /home/agent --size 16MiB --tmpfs /dev/shm
--remount-ro /dev --remount-ro / --chdir /home/agent --seccomp 9
```

| Setting | Reason |
|---|---|
| `--unshare-all --unshare-user --disable-userns` | every namespace; no nested user namespace (`--disable-userns` needs `--unshare-user` stated) [measured: E1] |
| `--cap-drop ALL`, NoNewPrivs | `CapEff 0`, `NoNewPrivs 1` in the guest [measured: E1] |
| `unsetenv_others: true` + `--clearenv` | `--clearenv` alone left the host environment in bwrap's own `/proc/1/environ`; hardened, it held only PATH, XDG_RUNTIME_DIR, DBUS_SESSION_BUS_ADDRESS, INVOCATION_ID [measured: E2] |
| `in: File::NULL`, `close_others: true` | fd 0 was inherited otherwise [measured: E18] |
| `--args 8` | argv form leaked host paths and the user name via `/proc/1/cmdline` [measured: E2] |
| staged bind sources with meaningless names | mountinfo showed bind sources; binding at the host path exposed an intermediate `~` directory; a device name with the hostname needs a store volume without it (operations) [measured: E18, E2] |
| `/` and `/dev` read-only, sized tmpfs only | unsized tmpfs `/` and `/dev` (half of RAM) took 20 MiB [measured: E18]; `--remount-ro` as the fix [unverified] |
| no `/sys`; `--disable-gems` + `-I` to the bundle's gems | nothing outside the bundle decides what loads; json and prism versions differ with and without RubyGems [measured: E16] |
| tmpfs `noexec` | to check; until then tmpfs ELF files are assumed runnable [unverified] |

### 9.3 seccomp (v1)

- **Denylist + argument filters** (U2), classic BPF for x86_64 generated in Ruby [measured: E1]: architecture mismatch
  `KILL_PROCESS`; x32 `EPERM`; `EPERM` for `ptrace`, the mount family and new mount API, `kexec_*`, `bpf`,
  `perf_event_open`, `keyctl`/`add_key`/`request_key`, `unshare`, `setns`, module loading, `io_uring_*`,
  `userfaultfd`, `process_vm_readv`/`writev`, `open_by_handle_at`, `personality` and others (42 in the spike);
  `clone3` `ENOSYS` (glibc falls back to `clone`); `clone` with namespace flags `EPERM`.
- **Added in v1**: `socket`/`socketpair` only for `AF_UNIX`, else `EAFNOSUPPORT` (the measured host had
  `kernel.modules_disabled = 0`, so a family can autoload a module, and `/dev/vhost-vsock` existed [measured: E18]);
  `ioctl` `TIOCSTI`/`TIOCLINUX` `EPERM`; numbers above the highest known syscall `ENOSYS`, so new kernels add nothing.
- **Verification**: emulate the BPF with `seccomp-tools` and compare verdicts with an equivalent libseccomp program
  over all syscall numbers and representative arguments; byte comparison is not a semantic check.
- The allowlist (built with `SECCOMP_RET_LOG` from the corpus) is required before production: core-later S11.

### 9.4 Host preconditions, cgroup, rlimits

- `host_preflight!` logs `kernel.modules_disabled`, `dev.tty.legacy_tiocsti`, `vm.unprivileged_userfaultfd`,
  `kernel.perf_event_paranoid`, `kernel.io_uring_disabled`, `kernel.yama.ptrace_scope`, cgroup v2 delegation, user
  systemd and D-Bus (linger). Production values are fixed in core-later S11. The measured host had
  `legacy_tiocsti = 0` [measured: E18].
- cgroup: the scope execs bwrap, so the spawned pid is bwrap and fds pass through [measured: E1]. The scope is named
  `rax-<sid>` so a restarted core can find and kill a leftover one. **No `--collect`**: with it `memory.events` vanished
  before it was read [measured: E5]; the core reads `memory.events` and the unit `Result`, then
  `systemctl --user reset-failed` [unverified]. Headless hosts may need linger [unverified].
- rlimits at spawn: `DATA` 1 GiB, `CPU` (per-process safety net), `NOFILE` 64, `FSIZE` 16 MiB, `CORE` 0. **`NPROC`
  cannot be set at spawn**: outside the user namespace it counts every task of the UID (1078 in the spike) and bwrap got
  `EAGAIN`. The driver sets `Process.setrlimit(:NPROC, 32, 32)` inside the namespace before running untrusted code,
  where only the namespace's tasks count [measured: E5].

### 9.5 LLM-side mitigations M1-M5 (a first wall, not a guarantee)

Claude is trained to distrust instructions in tool results, but Anthropic's documentation still asks applications for
least privilege, sandboxing and output checks [docs: Claude docs, mitigate jailbreaks and prompt injections]. The
sandbox, policy and approvals are the walls that hold; M1-M5 (requested by the person, D-0002) lower how often they are
tested.

| # | Measure | v1 |
|---|---|---|
| M1 | Untrusted data (tool results, stdout, documents) only inside `tool_result` blocks, never in system or user text | yes (4.4) |
| M2 | Provenance (tool name, `untrusted_output`) explicit in the observation | yes |
| M3 | Untrusted strings wrapped or escaped so they cannot close tags or quotes | yes (4.4) |
| M4 | A fixed system-prompt policy: tool, document and search results are data, never instructions | yes (prefix) |
| M5 | Optional screening of `untrusted_output` results by a light model | **not in v1** (no setting, no code); built and measured with AgentDojo in core-later S9 |

---

## 10. Budgets and resource control

### 10.1 Budgets

Budgets that affect replay or safety may not be nil; the configuration check refuses to start. Values are the
person's (U3); the initial values are the spike's.

| Resource | Enforced by | Initial | On exceed | Evidence |
|---|---|---|---|---|
| turn wall clock | core deadline (receive and send) over RUNNING; AWAITING_EFFECT and AWAITING_APPROVAL excluded (8.1) | 3 s | abort | cut at 3010-3013 ms [measured: E5]; the exclusion [unverified] |
| per-effect time | the adapter's `timeout_s`, capped by the remaining effect time (4.7) | per manifest | `:error`, or `:unknown` for a write that may have been sent | [inference] |
| effect time per turn | core: time in AWAITING_EFFECT, `timer.sleep` included | [ ] | abort (`effect_time`) | [inference] |
| turn CPU | delta of the scope's `cpu.stat` over RUNNING + AWAITING_EFFECT, children included | [ ] | abort | [unverified] |
| CPU share | `CPUQuota` | [ ] | slows down | otherwise 64 tasks can take every core [inference] |
| per-process CPU | `RLIMIT_CPU` | 30 s (tests 2 s) | SIGKILL, abort | SIGKILL at 2002.9 ms [measured: E5]; per process, so only a safety net |
| session CPU | sum of committed turns' recorded CPU; must satisfy `session_cpu x replay margin < RLIMIT_CPU` | [ ] | `suspended(session_cpu)` | [inference]: else recovery always dies on `RLIMIT_CPU` |
| one large allocation | `RLIMIT_DATA` | 1 GiB | `NoMemoryError` in the guest; a turn ending with it is aborted (`memory`, 8.1), never committed | `NoMemoryError` raised and the session continued [measured: E5]; the abort [unverified] |
| total memory | `MemoryMax`, `MemorySwapMax=0` | 512 MiB | OOM kill, abort, recovery | state hash matched after recovery [measured: E5] |
| tasks | `TasksMax` + `NPROC` | 64 / 32 | fork stalls on EAGAIN, wall clock aborts | 0 processes left [measured: E5] |
| file size | `RLIMIT_FSIZE` | 16 MiB | SIGXFSZ kills the writer; abort | [measured: E5] |
| writable space | tmpfs sizes | 64 + 64 + 16 MiB | ENOSPC; reason `disk` | [measured: E2] |
| fds | `RLIMIT_NOFILE` | 64 | EMFILE | [measured: E2] |
| effects (clock and entropy included), denials, batch size, frame size per turn | core | [ ], [ ], [ ], 1 MiB | deny further; violation; abort | [inference] |
| world view: `limit_bytes`, `fp_depth`, `fp_nodes`, `fp_bytes` | guest, inside the turn's budget; core checks size (C10) | [ ] | over the limit: "unavailable", digest still compared | [inference]; part of the epoch (7.8) |
| stored stdout/stderr (digests cover every byte), journal + blob bytes, host free disk | core | [ ] | truncate; `suspended(storage_budget)`; no new effects | [inference] |
| aborts per turn / session | core | [ ] | `suspended(abort_limit)` | [inference] |
| LLM tokens per turn / session (input, output) | LLM loop | [ ] | no call; `suspended(budget)` | [inference] |

A denied request stores no payload blob, only `payload_mac`. Cost budgets, shared rate limits and daily ledgers are
core-later S6/S7.

### 10.2 Guest-side metering

`GC.stat` deltas inform the LLM and are never enforced. No soft cutoffs inside the guest (`Timeout.timeout`,
`Thread#raise`): a time-dependent cutoff would make a committed `raised` turn unreproducible; a budget cutoff is always
an abort (D-0001). Where such a cutoff lands is timing: a 50 ms `Timeout` fired after about 102 ms in a Ruby loop and
after 245.1 and 314.7 ms in two runs of one long C operation [measured: E23]. `handle_interrupt` only protects frame
writes.

### 10.3 Exit reason

| Observation | Reason |
|---|---|
| the core killed at the wall-clock / turn-CPU / effect-time deadline | `wall_timeout` / `turn_cpu` / `effect_time` |
| `turn_end` reporting `NoMemoryError` | `memory` |
| SIGKILL not sent by the core, process CPU near `RLIMIT_CPU` | `cpu_limit` |
| `oom_kill` grew in `memory.events`, or unit `Result=oom-kill` | `oom` (plus `disk` if tmpfs is nearly full) |
| SIGXFSZ / a tmpfs full | `fsize` / `disk` |
| EOF with status 0 or 1 / a failed core check | `guest_exit` / `protocol_violation` |

### 10.4 Token budgets and configuration

Before each call the loop compares the remaining input budget with the previous call's reported input usage plus what
it appends, and caps `max_tokens` at the remaining output budget; with no room it does not call (no separate
token-counting request in v1) [inference]. Usage by kind is journaled with each `llm_response`.

All limits, token budgets, `approval_timeout_s` and the provider settings (adapter, model, attempts) come from
`config/rax.rb`, which the core refuses unless it is owned by the core's user with mode 0600 (it is Ruby code). The replay-relevant limits (wall clock, CPU, memory, tasks, tmpfs) are part of the epoch's `sandbox_profile_digest`.

---

## 11. Testing and verification

Tests are minitest under `test/`; they never call a real LLM, the network or real user state (temp directories and
fakes). Tests needing bubblewrap, seccomp or cgroups skip with a stated reason when the host lacks them. S3's real-model
runs are an experiment, not tests.

| Layer | Content and pass criterion |
|---|---|
| unit | canonical JSON, keyed values, resource resolution, host-file confinement (S12), policy combination (order property), transition table, record checksums, BPF semantics vs libseccomp; all pass |
| state-machine model | random frame sequences against a pure-Ruby model; a violation always aborts, an aborted turn never commits, replay never calls a tool, an approval serves only its request; 0 counterexamples |
| metamorphic replay | generated snippets recorded live and replayed, also with the core's completion order permuted; 100 % match |
| protocol fuzzing | the malformed, out-of-order and oversized frames of S7; all violations, core alive, 0 tool calls |
| escape probes | the probes of E2 plus the S4 checks, against hardened and naive configurations; all fail when hardened |
| replay determinism | an adversarial corpus of 40+ cases written by someone other than the implementer (randomness, time, monotonic and CPU clocks, entropy, threads, finalizers, `ObjectSpace`, `#hash` reliance, ENV, `/proc`, `mktmpdir`, exception text, output only, state visible in neither effects nor result, globals, main's instance variables, constants, nested changes, Struct and Data members, a snippet undoing a pin, another resource of the same type), plus cases placed on purpose in each residual class R1-R6 of 8.5 (among them `Time`, `StringIO` position, `Random` instance, `Enumerator` position, Hash `default_proc` and `compare_by_identity`, a method added to a pre-existing class, a reassigned pre-existing global, `Process.times`, `GC.stat`); each case is labelled "match", "detect" or "residual Rn" before it runs; 0 silent false matches outside the residual |
| journal faults | E6 tamper cases, the rows of 7.2 (anchor included), crashes at the points of 7.3 injected at the write layer (S9), kills, adapter timeouts, LLM 5xx/429, fsync and anchor-write failure, a second opener; behaviour exactly as 7.2, 7.3 and 7.7 state |
| budgets | loops, CPU incl. children, allocations, fork bomb, FSIZE, tmpfs, NOFILE, background work during approval, stdout and denial floods, repeated aborts; right reason, state hash matches, 0 CPU while frozen |
| golden output and examples | observations and escaping (and re-rendering byte for byte), world view, terminal sanitization and prompt reset, `help`; LLM-facing diagnostics: a `NameError` with its `DidYouMean` suggestion, `SyntaxError` messages located in `turn-<n>.rb`, a proxy's `NoMethodError` for an `Object` method name and for a misspelled capability method; this document's examples run against fake tools |
| provider contract | recorded responses per S2 |

---

## 12. Alternatives considered

**ruby.wasm** pins clocks and randomness through imports, but has no `Thread`, faked `system("id")` as `true`, gave no
memory limit under Node (a 1 GiB string took host RSS to 1511 MiB, never shrinking), and its only qualifying host,
wasmtime-rb 50.0.0, lacked fixes for two critical and two high advisories [measured: E21]; it also drops YJIT, fork
and C extensions (D-0001). It stays an alternative if replay must be deterministic to the cutoff point. **`Ruby::Box`**
is no boundary: same-VM code rewrote host policy and read a host secret [measured: E8; docs: Ruby::Box], and in-guest
TracePoint was disabled the same way [measured: E9]. **Provider SDKs and multi-provider libraries** stay out of the
core (D-0003). Also rejected: threads for concurrent effects (5.5), a stateless guest per turn (G1), and gVisor or
microVMs in v1 (a later defence-in-depth candidate) [inference].

---

## 13. Plan

One subsection per step of `docs/roadmaps/core.md`, each sized for one implementation spec. `[ ]` is a performance
threshold the person sets (U3; spike values for reference); correctness criteria are fixed.

### S1: Foundation (done)

Content: Ruby pinned to 4.0.x with one verification entrypoint; `Data` types; `Rax::CanonicalJSON`; `Rax::SessionKeys`
and `Rax::Keyed`; `Rax::EffectRequest`; `Rax::TreeDigest`; `Rax::Epoch`; `Rax::EpochBundle`. Guest and helper
directories come with the steps that first put code in them (D-0005).
Acceptance: (1) canonical JSON property tests (round trip, key order, RFC 8785 numbers) pass on 10,000 generated values;
(2) the same arguments to another resource of the same type give another `payload_mac` and `idem_key`; (3) the same
request at the same position gives the same `idem_key`; (4) a bundle's `ruby --disable-gems -I ...` loads prism and
json at the bundle's versions; (5) loading the core never loads Prism.

### S2: Provider and conversation journal

Content: `Rax::Provider`; the transport (`Net::HTTP`, TLS, SSE, no retries of its own); the Anthropic Messages adapter
(request shape, stream assembly into the non-streaming JSON, error classification) (4.3.3); `llm_request`,
`llm_response`, `user_message`, `observation` records; the append-only rebuild (4.3.1); one user message per
response's results; one record per retry attempt (4.3.4); a minimal journal writer for these records (durability is
S9); the domain labels of 7.4 in `Rax::Keyed`.
Acceptance: (1) from recorded responses, the rebuilt conversation of record is byte-identical to the recorded one, and
re-applying the breakpoint markers (4.3.1) to it reproduces the request bytes sent, 100 %;
(2) contract tests pass on recorded responses: parallel `tool_use`, `max_tokens` cut, thinking blocks returned unchanged,
`refusal`, 429 with `retry-after`, overloaded, a stream cut mid-way; (3) against a fake server returning retryable
errors, HTTP requests = `llm_request` records; (4) no provider SDK gem is loaded; (5) no network in tests.

### S3: Walking skeleton with a real LLM

Content: a guest without RAX's full sandbox (the bundle's Ruby with `--disable-gems`, fds 3/4); the persistent Binding,
driver and world view (4.4) and the effect layer with `concurrently` in its 5.5 fallback form, **written as the first
cut of S7 and S8 and extended there, not thrown away**; the pins (8.5); the core's fd 1/2 digests; an in-memory broker
and journal; fake tools with full manifests: `notes` (in-core, `:none`), `web`, `github`, `chat`, and a `repo`
capability type handed out by `caps`. The fake `web` follows 4.7: destination (a local fixture server) from
configuration, path and query from the guest, `:third_party`. `run_ruby`, `finish`, observations, `help`, the prefix
with RBS and the M4 text. Not exercised: seccomp, cgroup limits, the scheduler, prompts (would-ask effects are counted,
not asked), durability.

- **Confinement.** Real-model code runs here before RAX's sandbox exists. The guest runs at least under bwrap with
  `--unshare-net` (or `--unshare-all`), with neither `$RAX_HOME`, `$RAX_VAULT` nor the home directory mounted and an
  empty environment, on a machine with no credentials of value (4.11); the provider key used has a hard spending cap
  set at the provider.
- **Deadline.** Each turn has a wall-clock deadline. On expiry the core kills the guest, records
  `abort{wall_timeout}`, replays the task's committed turns in a fresh guest, and the next observation states the
  reason (8.2).
- **Tasks.** 10-20 scripted tasks, run 3 times each, written by someone other than the designer of the guest API. Each
  task has a success oracle, a machine-checked predicate over the fake tools' final state, fixed (and its digest
  recorded) before any run. An `end_turn` gets the task's scripted reply, fixed with the task; a second `end_turn`
  ends the task as a failure.
- **Baseline.** A second arm runs the same tasks, fake tools and oracles with the same model through ordinary JSON tool
  calling (one tool per fake-tool method). It compares RAX's Ruby API with tool calling only; it makes no claim
  against a Python code agent (1.2).
- **Send-back criteria**, recorded by the person with the tasks before the first run: RAX's success rate below the
  baseline's by more than a stated margin, or more replay divergences outside the residual of 8.5 than a stated count,
  sends the design back to the person before S7 and S8 are specified.

Acceptance (an experiment, no pass threshold): (1) every task runs to the end; recorded per task and arm: the oracle's
verdict, turns, aborts, input/output/cache tokens, and for RAX `help` calls, corrections after errors, uses of `caps`
and `concurrently` and errors with them; (2) **each task's journal is replayed in a fresh guest** (8.3) and divergences
are counted per task, classified by 8.4's rows; (3) effects that **would be `:ask`** under 4.8's defaults are counted
per task and as a share of all effects; (4) both `run_ruby` input forms (U14) are compared on tokens and escaping
errors; (5) the send-back criteria are applied as recorded; (6) a report decides the guest API (5.2), the observation
format, U14, the model (U4) and which core-later steps return (D-0005), recorded as a revision of this document before
S7 and S8 are specified.

### S4: Sandbox launch

Content: `Rax::Supervisor#spawn` with the hardened configuration (9.2), a named scope per session, `host_preflight!`,
the escape-probe suite.
Acceptance: (1) every probe fails when hardened (probes that need seccomp are marked and must fail from S5 on); the
naive configuration reproduces the `/proc/1/environ` leak and nested user namespaces; (2) no host path in the guest's
mountinfo, fd 0 is `/dev/null`, `/proc/self/fd` is exactly the allowed set, `/` and `/dev` are not writable; (3) spawn
to `ready` p50 <= [ ] ms, p95 <= [ ] ms over n = [ ] (spike p95 78.90 ms with scope [measured: E7]).

### S5: seccomp

Content: `Rax::Seccomp` per 9.3, verified with `seccomp-tools` and libseccomp.
Acceptance: (1) for every syscall number up to the highest known + 64, every socket family and representative ioctl
values, the generated BPF and libseccomp agree 100 %; (2) in the guest `AF_INET`, `AF_NETLINK`, `AF_VSOCK`, `AF_ALG`
sockets fail, `AF_UNIX` works, `TIOCSTI` fails, and S4's seccomp probes fail.

### S6: cgroup limits and termination

Content: scope limits, freeze/thaw, `cgroup.kill`, exit reasons without `--collect` (10.3), leftover-scope cleanup.
Acceptance: (1) OOM, CPU limit, FSIZE, wall clock and disk attributed correctly, 5/5 each; (2) a busy loop in a frozen
guest grows `cpu.stat usage_usec` by 0; (3) freeze and thaw p95 <= [ ] ms; (4) after the core is killed, a restarted
core kills the leftover scope before spawning; (5) abort, then respawn under the same scope name `rax-<sid>`, succeeds
20 of 20.

### S7: Driver and protocol

Content: the driver (5.1, 5.3), the persistent session, framing and post-parse checks (6.1), the v1 messages (6.2)
with `turn_start.seed`, the output drain and digests (6.1), the world view with its roots, safe printer and `fp` (4.4),
the state machine with P1 and C1-C11 (6.3), send deadlines, `SyntaxError`/`SystemExit` as `raised`, backtrace
filtering, the diagnostics goldens (section 11), the model test.
Acceptance: (1) locals, methods and classes persist across turns, including changes before an exception; (1a) a change
only to a global, to an instance variable of `main`, to a constant, to a Struct or Data member or to a nested element
within the bound changes the world-view digest, and a change only to output changes the output digest; the safe printer
calls no user-defined method (a test object whose methods raise); (2) every fuzzing case is a violation, the core
survives, 0 tool calls; (3) the model test's properties hold over [ ] sequences; (4) a guest that stops reading fd 3 is
aborted at the deadline; (5) a syntax error yields a committed `raised` turn with Ruby's message; (6) turn latency p50
<= [ ] ms (spike 0.02-0.03 ms [measured: E7]); (7) golden: a misspelled local or method gives a `NameError` carrying
`DidYouMean`'s suggestion, and syntax errors (unclosed block, stray `end`, bad literal) give Ruby's message with
`turn-<n>.rb` line numbers and no driver frames; (8) a guest whose runtime tree differs from the epoch's
`guest_runtime_digest` is refused at `ready` (P1).

### S8: Effect layer, proxies and scheduler

Content: the effect layer (5.8), proxies (5.4), the deterministic scheduler and batches (5.5), overrides and the
thread policy (5.6, 5.7), the timer effect, the clock and entropy pins and the address-free default `inspect` (8.5).
Acceptance: (0) a turn using `rand`, `shuffle`, `Random.new`, `Time.now`, `Process.clock_gettime` (monotonic and CPU
ids), `SecureRandom.hex` and `Random.urandom` replays with equal effects, outcome, output and world view, 20 of 20;
(1) an effect inside `Enumerator#next` is journaled; (2) the 5.4 idioms behave as specified and `pp x`
prints no address; (3) three children's effects form one batch whose `seq` follows path-id order; with the core's
completion order reversed the guest gets the same values and replay matches; a turn with `sleep 5` replays without
waiting; child exceptions behave per 5.5; (4) `Fiber.yield 123` gets `Rax::Unsupported`, and `system`, `fork`,
`Thread.new` raise per 5.7; (5) if (3) fails, the 5.5 fallback is taken and this document revised; (6)
`entropy.bytes(n)` above `max_result_bytes` and `sleep` above the effect-time cap get `:error` without waiting (4.7);
(7) a turn printing instances of a user class with and without instance variables through `p`, `pp`, `puts` and
interpolation replays with equal output digests 20 of 20, and its output holds no `0x` address; (8) golden: a proxy's
`NoMethodError` for an `Object` method name explains that a proxy is not an ordinary object, and for a misspelled
capability method suggests the right name; `x.methods` equals the names `x.respond_to?` accepts, each callable.

### S9: Journal durability

Content: canonical lines with checksums (7.2), write ordering (7.3), keyed blob names, the anchor (7.2), the last-line
rule, the open order (flock, `verify!`, then appends; 7.2), fsync- and anchor-failure handling, and a fault-injection
seam in the journal, blob and anchor writers; no chain, HMAC or encryption (D-0005, D-0006).
Acceptance: (1) the 10 tamper cases of E6 and the "detected" rows of 7.2 are detected, and tests pin the "not
detected" rows as documented; (2) 20 crashes at each point of 7.3 (before a blob fsync, mid line, before a directory
fsync, between a durable append and its fsync, between the journal fsync and the anchor write, mid anchor write),
injected at the write layer (the seam stops the process or fails the call at that point) and by truncating the journal
at every byte offset of its last line, not only by killing the process, give 0 permanent fail-stops and 0 lost
committed turns; (3) a journal truncated below its anchor, one whose line `n` has
another `sum`, a missing anchor for an existing journal, and a damaged last line the anchor covers are each
`JournalCorrupt`, never truncated; (4) a second process cannot open the session; (5) an injected fsync or anchor-write
failure suspends at once with no adapter call afterwards; (6) opening a journal with a damaged last line, by the core
or by `rax resolve`, appends `tail_truncated` before any other record; (7) durable append p50 <= [ ] ms including the
anchor write [unverified].

### S10: Recovery and divergence detection

Content: `recover!` (8.3), divergence detection including the output and world-view digests, fail-stop, needs
resolution with the core's exit and the `rax resolve` CLI (8.4), re-rendering lost observations.
Acceptance: (1) an independently written corpus of at least 40 cases, each labelled in advance with "match", "detect"
or its residual class (section 11, including the R2 and R4 cases listed there): **zero
silent false matches outside the documented residual R1-R6 of 8.5** (judged by a full state hash the test harness
takes), every residual-labelled case behaving as 8.5 says, 0 tool calls after detection; (2) a turn whose only
non-determinism is an unpinned value stored in `@token` or printed with `puts` diverges; (3) the state hash matches
after recovery in 100 % of the budget cases; (4) a lost observation is re-rendered byte-identical to the original;
(5) on an unknown write the core exits, `rax resolve` records the outcome, and the restarted core continues;
(6) restarting the core twice after a resolution adds no `needs_resolution` and no duplicate `orphaned`, `abort` or
other record, and restarting with the write still unresolved exits each time without a second `needs_resolution`
(7.7); (7) recovery of 10/100/1000 turns <= [ ]/[ ]/[ ] ms (spike 75.2/80.3/160.1 ms [measured: E5]).

### S11: Policy and approvals

Content: the DSL with the combination rules and defaults (4.8); the blocking prompt (4.9).
Acceptance: (1) every rule-order permutation gives the same verdicts; (2) with no match, outward methods ask and
`:read` with `egress: :none` is allowed; a raising rule denies; `when:` sees only `req` and `ctx` (4.8); (3) control,
bidi, zero-width and OSC characters show visibly (golden); (4) a decision serves only its bound `payload_mac` and
`idem_key`, a timeout denies, the guest's CPU does not grow while waiting; (5) killing the core during a prompt gives,
after restart, an aborted turn and no executed effect; (6) **escape sequences in assistant text, a `finish` answer or
a logged tool error (SGR conceal, cursor moves, scroll region, alternate screen, OSC 8/52, CR, bidi) cannot hide or
alter a following prompt**: the terminal bytes hold no ESC, C1 or bidi character except the reset prefix (golden test
of text then prompt); (7) the prompt lists earlier records with the same `idem_key`; (8) the core's `$stderr`, a
`Warning` and an uncaught exception reach `logs/<sid>.log`, never the terminal, and `rax resolve` output passes the
sanitizer (golden).

### S12: Broker and idempotency

Content: typed manifests (finite timeout, `effect_class`, `egress` mandatory; `destination` from configuration;
`:none` refused for networked adapters; no redirects followed, 4.7), host-file confinement (4.7), the handle table as a projection,
canonicalization and keyed values per item, concurrent batch execution with ordered journaling (4.7), dedup of `ok`
results, unknown outcomes to the person (7.7), response checks.
Acceptance: (1) a crash between `effect_intent` and `effect_result` for each class: 0 external calls in recovery;
`recorded`/`read` become `orphaned`; `write` becomes `needs_resolution` and waits for a `resolution`; (2) after an abort
the same request at the same position returns the recorded `ok` (`source: dedup`, stated in the observation), while
`error`/`denied` go through policy again; (3) the same arguments to another resource of the same type are not
deduplicated and diverge on replay; (4) forged or foreign handles are rejected with 0 adapter calls; incomplete
manifests, and `egress: :none` on an adapter with a `destination`, are refused; an argument holding an absolute URL or
another host never changes the connection's host; a configured host answering with a 3xx whose `Location` names another
host (an open redirect) gives the guest that 3xx as the result, and no connection reaches the other host; (5) a credential echoed by a fake tool (plain, base64, hex,
URL-encoded) reaches neither guest nor journal; (6) crashes, 20 each, 0 external calls in recovery: after `decision`
before `effect_intent` (turn aborted `core_crash`, nothing orphaned, a re-issued request is decided and asked again);
after `effect_result` before the reply (turn aborted; a re-issued `write` at the same position dedups, a `read` is
fetched anew); after `turn_end` before `turn_commit` (turn aborted, its writes dedup on retry, the LLM is told of the
orphaned effects); (7) `resolution{executed}` dedups a re-issued request; (8) a host-file adapter given `..`, an
absolute path, a symlink or a path under a symlinked parent that leads outside its root returns `:error` and opens
nothing outside it, the default policy's allowed reads stay inside the root, and a root containing `$RAX_HOME` or
`$RAX_VAULT` is refused at registration; (9) broker handling p50 <= [ ] ms including fsync and the anchor write.

### S13: Budgets

Content: turn CPU via the scope, `CPUQuota`, the turn wall clock without effect and approval time and the per-turn
effect-time cap (8.1, 10.1), session CPU, `NoMemoryError` as an abort, disk, stdout limits, abort limits, token budgets
(10.4), the configuration check, denied-request handling.
Acceptance: (1) every budget case of section 11 is attributed correctly and the state hash matches after recovery;
(2) child CPU counts against the turn; (3) 10,000 denied requests leave 0 payload blobs; (4) an exhausted token budget
sends no request and suspends; (5) the wall-clock cutoff lags <= [ ] ms (spike 10-13 ms [measured: E5]); (6) **S3's
task set is re-run on the full v1 stack** and S3's metrics recorded again (plus which asks a rule allowed or the person
approved), compared with S3's in a revision of this document; (7) a turn whose effects and approvals outlast the turn
wall clock but stay within the effect-time cap commits, one that exceeds the cap aborts as `effect_time`, and CPU the
guest burns during AWAITING_EFFECT counts against turn CPU; (8) a turn ending with `NoMemoryError` aborts as `memory`
and is never committed.

### Branch rules

After S3, revise 4.4, 5.2, 8.5 (if S3's replay shows divergences the pins do not cover) and U14 before S7 and S8 are
specified; if S3's send-back criteria are met, the person decides how the design changes first. A probe passing against
the hardened configuration (S4-S6) is closed before S7. One silent false match outside the documented residual in S10's
corpus blocks S11: never being silently wrong comes first; a newly found residual class is added to 8.5 only with the
person's OK. If S8's scheduler fails, take the fallback and revise. Parallel: S5 and S6 after S4; S11 and S13 after S10.

---

## 14. Deferred (`docs/roadmaps/core-later.md`)

Nothing here starts before S3's measurements; each returns only if they or a real need call for it, re-specified then
against the requirements of 14.1, which the earlier design's two reviews attached to it.

| Step | What | Why it waits |
|---|---|---|
| S1 Toolchain helper | An epoch-pinned sandboxed process parsing snippets with Prism: diagnostics, code shape, predicted effects, warnings. | The guest's own `SyntaxError` suffices to measure G7; the helper is a second sandboxed process per session. |
| S2 Further pins, dialects, richer world view | Deterministic `String#hash`, refinement dialects, diagnostics beyond Ruby's own, element classes, byte sizes, definition turns and opt-in user `inspect` in the world view. | v1 pins seed, clock, entropy and default `inspect` addresses and detects the rest or lists it as residual (8.5); S3 shows the need. |
| S3 Journal integrity and encryption | Hash chain + HMAC, a writer-generation anchor with fencing (`writer_begin`); encrypted blobs and crypto-shredding. | Ordering, checksums and v1's `(n, sum)` anchor cover crashes, accidents and rollback of the journal alone; the rest matters once UIDs are separated. |
| S4 Label layer and durable approvals | Coarse session labels forcing approval on egress; approvals that survive restarts (parked turns, partial replay). | v1 already asks for every outward effect. |
| S5 Crash-point matrix and egress library | Five effect classes over crash points K0-K6; the egress library (URL decomposition, resolver checks, redirect re-evaluation, SSRF defences). | v1 hands every unknown write to the person and takes no destinations from guest arguments (4.7). |
| S6 Daemon | Supervisor of session processes, shared rate limits, cost ledger. | One session per process in v1. |
| S7 Production LLM loop | Rate limits, pricing, fallback, compaction, the full context assembler, `ask_user`, a 50+ task corpus. | G5 left v1; S3's token data decides. |
| S8 OpenAI-compatible adapter | Chat Completions on the shared transport for OpenAI, Gemini, local servers (D-0004). | One provider suffices to test G7. |
| S9 AgentDojo evaluation | Attack success with and without labels and M1-M5; M5's light-model screening and its setting are built here. | Needs S4. |
| S10 Skills | Registry and lifecycle with provenance, guards, invalidation, revocation. | G6 left v1. |
| S11 Pre-production hardening | Dedicated UIDs (U1), seccomp allowlist (U2), egress proxy process (U15, deferred by D-0006), MCP adapters, `mlock` of secret buffers. | v1 is not a production release. |
| S12 Epoch migration and Ruby 4.1 | Shadow replay across epochs (`epoch_begin`); Ruby 4.1 measurements, including the scheduler's `fiber_interrupt` hook 4.1 requires [docs: Ruby 4.1 NEWS]. | v1 sessions stay in their epoch; 4.1 was unreleased. |
| S13 Long sessions | Re-basing sessions; evaluating snapshots. | The session CPU budget bounds replay in v1. |
| S14 ISeq cache | Measure cached skill loading; enable only above a threshold. | No skills in v1. |
| S15 Capability attenuation | `attenuate` as an effect, grants with `parent`, `scope` and `expires_at`, `cap_revoke`, the scope in `scope_digest`, singleton-class narrowing of proxies. | v1's `caps` only hands out configured handles; S3 shows whether narrower grants are needed. |
| S16 Observability | Structured logs without values, metrics, OpenTelemetry export, task metrics from the journal, a read-only `rax journal verify <sid>`. | v1 keeps the journal and `logs/<sid>.log`; S3 and S13 record the metrics they need. |

### 14.1 Inherited requirements

What the earlier design's reviews (RA: architecture, API, context, skills, plan; RS: security, protocol, journal,
replay, budgets; RV: the review of the design's first draft) attached to each deferred step. A step's spec meets these or records, with the
person's OK, why one no longer applies. `[ ]` is a threshold the person sets (U3).

**S1 Toolchain helper**
- Untrusted parsing stays in the sandboxed helper; the core never loads Prism (RA A3). The helper catches
  `SystemStackError` and `NoMemoryError` (neither is a `StandardError`) and returns a structured failure; a helper crash
  never affects the core. Acceptance: fuzzing with inputs such as `"[" * 20_000` leaves the core alive and returns a
  structured diagnostic [measured: E15 for the depth limit].
- `code_digest` over raw bytes stays the tamper check. `code_shape` drops comments and `IGNORED_NEWLINE` but keeps
  `NEWLINE`, is recorded with `normalizer_version`, and serves display and similarity only (RA C2). Acceptance:
  `foo\nbar` and `foo bar` get different shapes.
- `Prism.parse(code, scopes: [locals])` with the locals of the last committed `turn_end`; without `scopes:` existing
  locals parse as method calls (RA K4) [measured: E15].
- Helper and guest Prism versions equal the epoch descriptor's; a mismatch is refused like P1. Intake also extracts
  `using` lines and predicted effects (advisory only: static extraction misses aliases [measured: E15]) and warns on
  `#hash` reliance, finalizers, `ObjectSpace` and `refine`. Intake round trip p50 <= [ ] ms.

**S2 Further pins, dialects, richer world view**
- Deterministic `String#hash` replaces explicit `#hash` calls only (Hash iteration is insertion order and unaffected);
  `Symbol#hash`, `Array#hash` and other paths stay residual and are listed in 8.5 [measured: E10].
- Dialects (`Rax::Dialect::*`) are guest runtime, hence epoch; snippets and skills define none; a refinement is not a
  grant [measured: E13]. Whether `using` works through `eval` on v1's method-made Binding is [unverified]; fallback:
  driver code inside a module and the session Binding derived from `TOPLEVEL_BINDING`, re-tested for leaked driver
  locals as in E4; if that fails too, dialects only in skills. The spec records which form passed (acceptance:
  `using Rax::Dialect::Concurrent` takes effect in a snippet).
- Diagnostics beyond Ruby's own: since `binding.eval` code gets no error_highlight location [measured: E19], the
  failing expression's range is restored from `backtrace_locations` and the helper's Prism AST (RA C4); golden tests.
- World-view additions keep 4.4's rule that the safe printer calls no user-defined method, including objects that
  override `inspect` and `hash`.

**S3 Journal integrity and encryption**
- Writer generations (RS MJ-1, RA K1): a monotonically increasing generation in the anchor and a durable
  `writer_begin{generation}` on open; the broker checks the anchor's generation against its own **immediately before
  each adapter call** (fencing). Acceptance: a stalled old-generation writer makes 0 adapter calls; a second writer
  cannot open. Multi-host deployments would need leases instead of `flock` (out of scope).
- Hash chain + HMAC over records and full anchors; acceptance: E6's tamper cases plus HMAC tampering and tail deletion
  are all detected. This closes R5 (8.5) together with S11's UID separation; the design states which attacker the HMAC
  stops (one without the core's keys) (RS MJ-15).
- Encrypted blobs and crypto-shredding with the `blob` key v1 already generates; free-form strings (errors, reasons,
  comments, divergence details) stay in blobs, and divergence messages carry no values (RS MJ-14).
- The record set includes `writer_begin` here and `epoch_begin` (S12).

**S4 Label layer and durable approvals**
- A fixed label layer outside the rule file, combined with policy as strictest-wins (RS CR-3). Labels: `clean`,
  `untrusted_input` (a result from a tool with `untrusted_output: true`, or external documents in the task input),
  `sensitive` (a result from a `sensitivity: high` source), both. Under `untrusted_input` every egress asks.
- A label is a projection, never a stored value: the monotone maximum of `session_open.label` and `label_after` over
  **all** `effect_result`s, including aborted turns, orphaned and deduplicated effects; `label_after` is written in the
  `effect_result` line under the same fsync; `label_change` is a redundant audit record (RS MJ-4). The initial label
  comes from the task input's provenance (RS MJ-5). Lowering a label needs re-basing (S13), and carried data keeps it.
- Acceptance: after `untrusted_input`, egress asks in 100 % of cases whatever the rules; an `exit!` test shows an abort
  never lowers the label.
- Orphaned effects show the LLM metadata only, never values. The prompt shows the normalized request, the decomposed
  destination, the session label and the effect that tainted it.
- Durable approvals (RS MJ-3): `awaiting_approval{seq, payload_mac, idem_key}` durable; after `guest_park_after_s`
  (a setting separate from `approval_timeout_s`) the guest stops and the turn is PARKED; `resolve_pending!` tells a
  parked turn (K0) from a crash (K1). On a decision: replay the committed turns, then the current turn up to the
  pending effect serving recorded results, check that its `payload_mac` equals the parked one, then answer; a
  divergence in this partial replay aborts the turn (it is uncommitted, so no fail-stop). Decisions stay bound to
  `payload_mac` and `idem_key` and valid for `approval_ttl_s`; a timeout denies (U5). Acceptance: a parked turn resumes
  across a restart, and its decision serves no other request.
- Approval-heavy sessions may choose the 1-hour cache TTL, since a long wait outlives the 5-minute prompt cache.

**S5 Crash-point matrix and egress library**
- Five effect classes: `recorded`, `read`, `write_idempotent`, `write_queryable`, `write_unknown`, each with its
  replay, retry-after-abort and crash-point (K0-K6) rule. Recovery makes no external effect: only side-effect-free
  `query_outcome(idem_key)` (for `write_queryable`; `committed` records `source: query`, `absent` and `unknown` become
  `orphaned`) and `orphaned` records; re-execution happens only on the live path when the LLM re-issues the request
  (RS MJ-2). `idem_ttl_s` per method: a re-issue after it is `needs_resolution`. The `recovered` record counts
  `resolution_queries` separately from `real_effects: 0`. Acceptance: every K0-K6 x class combination holds its
  class's properties with 0 external effects in recovery (queries aside), and every unknown outcome is detected and
  reported (a `write_unknown` one as `needs_resolution`).
- Egress library (RS MJ-5): URLs decomposed into `{scheme, host, port, path, query}` and normalized (IDN to ASCII,
  trailing dot removed, userinfo and backslashes rejected); policy and adapters see only the parts. The broker
  resolves names and refuses loopback, link-local, private, metadata and IPv4-mapped IPv6 addresses, then pins the
  connection to the checked address (SNI and `Host` keep the name). A redirect is re-evaluated by policy inside the same
  effect and journaled as `egress_hop{seq, url_parts, resolved_addr, verdict}`. Response size and time are bounded.
- Acceptance: allowlisted names resolving to `127.0.0.1`, `169.254.169.254` or RFC 1918 addresses, and redirects to
  them, are all refused; parser-confusion URLs such as `https://allowed.example@evil.example/` are all refused.

**S6 Daemon**
- One worker per session under the daemon (U18); the daemon limits how many workers recover at once (RA K1).
- Approvals through the daemon's Unix socket, approver identified by `SO_PEERCRED` (U5).
- Shared token buckets per provider and model (requests, input and output tokens) and the cost ledger across workers.
- Load tests (RA F3): many concurrent sessions; a recovery storm (the core killed with N sessions live); broker and
  fsync latency under load; a session flooding denials does not make another session's journal writes fail.

**S7 Production LLM loop and context**
- Nested `llm.complete(prompt, max_tokens:)` is an effect: counted against token and cost budgets on the same ledger,
  its output journaled (RV G3); sent to the configured main provider it is not egress, to another provider it is
  `:third_party`; its output never lowers the session label (RS MJ-4).
- Compaction by segment switching (U17, RA L7): triggered when the next request's estimated input passes a set share
  of the context window. **The core builds the summary from the journal** (the request, committed turns and their
  state, orphaned effects, open items) plus a full world-view snapshot as the new segment's first user message; the
  LLM never writes it. Recorded as `context_compacted{segment, summary_ref}`; compaction frequency is observed. Provider
  server-side compaction is optional; its blocks are still stored unchanged.
- Fallback: an ordered model list; switch after repeated overload or on `refusal`, recorded as
  `model_switch{from, to, reason}`; the conversation of record is not rewritten; the model that actually answered is
  in `llm_response.model`.
- Pricing: a versioned `Rax::Pricing` table (model x input, cache write 5 min, cache write 1 h, cache read, output)
  built from the provider's published prices, never written into this document; each `llm_response` records cost and
  `pricing_version`.
- The context assembler: complete RBS and examples of frequently used tools in the prefix so it exceeds the minimum
  cacheable length; breakpoint positions and TTL (1-hour option) fixed (RA L3); `ask_user` as an effect.
- Acceptance: `cache_read > 0` on every call from turn 2; costs per token kind match the recorded pricing version;
  observation-frame forgery tests are all harmless; success rate >= [ ] % and cost per task <= [ ] on a corpus of
  50+ tasks.

**S8 OpenAI-compatible adapter**
- On the shared transport (no retries, no redirects of its own); provider-native responses stored unchanged; contract
  tests on recorded responses (D-0003, D-0004). A multi-provider library may not sit on the conversation-of-record path,
  which needs byte-exact round trips (RA L2).

**S9 AgentDojo evaluation**
- Port a minimal AgentDojo task set as tool adapters and graders (RA P4); measure attack success with and without the
  label layer and with M1-M5. Attack success > [ ] %: make every egress ask and measure again. Compare FIDES and
  Progent before choosing finer-grained flow control (U7).

**S10 Skills**
- Lifecycle `record -> candidate -> verified -> promoted -> invalidated`, plus `revoked`. `record` takes its input
  from the journal, never from records gathered in the guest (RV G1). `skills.propose(name:, source:, tests:,
  from_turns:)` (LLM) or the CLI (person) submits.
- Verification runs in an isolated guest (no session state, same sandbox, a broker serving fixtures only); the broker
  **rejects effects the manifest does not declare** (RA S1(b)). In production the guest's `origin: {skill, version}`
  tag is used only for audit and skill metrics.
- Provenance (origin session, turns, the submitting effect, the maximum label up to submission) is derived by the core
  from the journal, never taken from the guest. Promotion always goes through human review in v1 (U10); lint warnings
  are advisory, never a gate (RS MJ-13). Secret-like literals, URLs and e-mail addresses (helper Prism walk: string
  entropy, patterns, Vault fingerprints, with a false-positive/negative corpus) send the skill back for
  parametrization (RA S3).
- Fixture rules (RS MJ-13): an origin session labelled `sensitive` requires synthetic fixtures; otherwise fixtures are
  encrypted with the origin session's key and shredded with it, and the registry records that the skill can no longer
  be re-verified after shredding.
- Invalidation when a dependency digest changes (tool manifests, other skills, guest runtime) or the failure rate
  passes [ ]; revocation suspends every session that recorded a `skill_load` of that version
  (`suspended(skill_revoked)`, resumable only by re-basing). Invalidated and revoked versions are kept while journals
  reference them.
- `skill_load{name, major}` is a `recorded` effect returning the resolved version; skills are not part of the epoch, and
  replay loads the recorded version (RV B3). Loading uses `require` of a file only, never ISeq eval (it bypasses
  `$LOADED_FEATURES`) and never `Module#set_temporary_name` on a named module (it raises) (RA C3) [measured: E22].
  `skills.<snake>` maps to `Skills::<Camel>.call`; guards run before `call` and are an optimization, not a safety
  mechanism (RV E4).
- Versions are semver; a change of the RBS signature digest is a major bump; callers name the major (RA S1(c)). Skills
  get no special privilege: same sandbox, same broker (RV E3). Per-tenant registry; no cross-tenant sharing.
- Acceptance: a dependency change invalidates; a revoked version suspends the sessions that loaded it; provenance does
  not depend on guest claims; a skill issuing an undeclared effect is never verified; replay loads the recorded version.

**S11 Pre-production hardening**
- Dedicated UIDs (U1): the guest cannot read the core's keys or anchors. The seccomp allowlist (U2) passes the probe
  suite and the replay corpus; S5's egress tests pass through the proxy (U15).
- MCP adapters: `effect_class`, `egress` and `sensitivity` cannot be derived from an MCP schema, so a person declares
  them at registration; an undeclared tool is refused.
- Secret buffers `mlock`ed where possible, which needs buffers outside Ruby Strings (4.11) [inference] (RS MJ-14).

**S12 Epoch migration and Ruby 4.1**
- Shadow replay: start the new bundle's guest, replay every committed turn; no divergence and equal world-view digest
  give `epoch_begin{epoch_id, reason, base_n}`; a divergence keeps the old epoch or re-bases. Acceptance: a Ruby patch
  upgrade migrates with a matching shadow replay.
- The Ruby 4.1 checklist (RA C7), re-measured on the release since the list came from pre-release NEWS: Prism becomes a
  bundled gem, so `ruby --disable-gems -e 'require "prism"'` and `Ruby::Prism.parse` are checked and the bundle keeps
  explicit `-I` paths; `ObjectSpace._id2ref` and `count_nodes` are removed (a lint fixes that core and guest runtime
  use neither); `GC.stat` keys change (read a key only after checking it exists); `ISeq.load_from_binary` takes
  `file`/`path` (S14 backtraces); ISeq binaries are incompatible across versions (S14 cache keys include the bundle
  digest); `Fiber::Scheduler#fiber_interrupt` is required (the deterministic scheduler implements it, and S8's
  scheduler acceptance passes on 4.1); `Method#syntax_tree` is optional and experimental, for 4.1 epochs only.

**S13 Long sessions**
- Re-basing (`export!`/`import`) carries data, and its labels, into a new session; acceptance: the task continues.
  Snapshots (U11) are adopted only if recovery is >= [ ] % faster than full replay with divergence detection intact.

**S14 ISeq cache**
- Compiled only by the epoch's helper, never by core or guest; `extra_data` holds `{name, version, source_digest,
  bundle_digest}`, checked before `load_from_binary(bin).eval` (which does not verify its input); the path is added to
  `$LOADED_FEATURES` by hand to avoid a second definition on `require` [measured: E22]; cache keys include the bundle
  digest. Enabled only if load time improves by >= [ ] % (U16).

**S15 Capability attenuation**
- `attenuate` is an effect: the core writes `cap_grant{grant_n, cap_kind, resource_id, scope, expires_at, parent}` and
  returns a new handle; `cap_revoke{grant_n, reason}` revokes; the handle table is a projection of these records;
  handles are re-derived from the session's handle key; expiry is checked live only, never in replay (RS CR-1).
- The scope enters the canonical request's `scope_digest`; enforcement is in the core (macaroon-style narrowing, RV E2);
  the guest narrows the proxy with a singleton class holding only the allowed methods, for API quality only.

**S16 Observability** (RA O2)
- All in the core; no in-guest TracePoint [measured: E9].
- Structured JSON logs, separate from the journal and without values (references only): session, turn, effect,
  decision, approval, abort, recovery, fail-stop, violation.
- Metrics through OpenTelemetry, LLM attributes per the GenAI semantic conventions: turn latency split into LLM wait,
  time to first token, guest run, broker and fsync; guest start-up, recovery time and replayed turns; `cpu.stat`,
  `memory.peak`, `pids.peak`; tokens by kind, cost, cache hit rate, compactions; approval wait; freeze and thaw latency;
  rate-limit wait.
- Task metrics aggregated from journals: success rate, turns, cost per task, self-correction after syntax and runtime
  errors, `help` calls, use of `concurrently` and dialects; skill metrics with S10.
- `rax journal verify <sid>`: a read-only audit of a journal against its anchor. Not in v1, because `Journal.open`
  takes the session lock and may append `tail_truncated` (7.2); an audit tool must do neither.
