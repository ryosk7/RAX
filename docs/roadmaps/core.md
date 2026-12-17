---
name: core
goal: RAX v1, an LLM agent harness whose harness functions are Ruby language features, with enforcement in a minimal trusted Ruby core and the agent in a sandboxed native CRuby, built to docs/design/rax-design.md (D-0001, D-0002, D-0005, D-0006). v1 keeps only what the goals G1-G3 and the central hypothesis G7 need; everything else waits in docs/roadmaps/core-later.md for S3's measurements.
---
## Steps

### S1: Foundation
status: done
purpose: The Ruby toolchain pinned to 4.0.x with a `make verify` entrypoint, Data types, Rax::CanonicalJSON, keyed values, the canonical effect request, the epoch descriptor and the epoch bundle. The guest and helper directories are created by the steps that first put code in them (D-0005). Acceptance criteria: design, Plan, S1.

### S2: Provider and conversation journal
status: todo
purpose: Rax::Provider with the Anthropic adapter over the standard library's Net::HTTP and SSE (no provider SDK, D-0003, D-0004); LLM requests and provider-native responses journaled; the conversation rebuilt by appending, byte-identical. Acceptance criteria: design, Plan, S2.

### S3: Walking skeleton with a real LLM
status: todo
purpose: A guest without RAX's full sandbox (at least bwrap without network, RAX's state or the home directory, and an empty environment; a spending-capped provider key), the first cut of S7's driver and world view and S8's effect layer, the minimal pins, an in-memory broker and fake tools with full manifests run scripted tasks with a real model, to measure whether the LLM can work through RAX's Ruby API including `caps` and the `concurrently` fallback (goal G7). Tasks are written by someone other than the API's designer and judged by oracles fixed before any run; a baseline arm runs them through ordinary JSON tool calling; turns have a wall-clock deadline with abort and replay; each task's journal is replayed to count divergences, and effects that would ask under the v1 policy defaults are counted. Send-back criteria are recorded before the first run. Its results decide the API, the observation format and what of core-later.md comes back (D-0005, D-0006). Acceptance criteria: design, Plan, S3.

### S4: Sandbox launch
status: todo
purpose: Rax::Supervisor spawns the guest under the hardened bubblewrap configuration; host preconditions are checked; the escape-probe regression suite passes. Acceptance criteria: design, Plan, S4.

### S5: seccomp
status: todo
purpose: The v1 denylist with socket/ioctl argument filters and ENOSYS for unknown syscalls, checked against libseccomp. Acceptance criteria: design, Plan, S5.

### S6: cgroup limits and termination
status: todo
purpose: systemd --user scope, memory and CPU limits, freeze/thaw, kill, and correct attribution of why a guest ended. Acceptance criteria: design, Plan, S6.

### S7: Driver and protocol
status: todo
purpose: The guest driver, the persistent session (locals, methods and classes survive turns), fd 3/4 framing with the per-turn seed in turn_start, the core's stdout/stderr capture and digests, the world view with globals, main's instance variables, constants and the bounded content digest fp, the turn state machine with its host checks (P1 also compares the guest runtime's tree digest), and golden tests of Ruby's LLM-facing diagnostics (NameError suggestions, SyntaxError messages) (D-0006). Acceptance criteria: design, Plan, S7.

### S8: Effect layer, proxies and scheduler
status: todo
purpose: The Fiber-based effect layer, capability proxies that behave like ordinary Ruby objects (handles only; attenuation is core-later, D-0006) with golden NoMethodError texts, clock and entropy as recorded effects, an address-free default inspect so printed objects replay identically, and the deterministic Fiber scheduler for concurrent effects. Acceptance criteria: design, Plan, S8.

### S9: Journal durability
status: todo
purpose: JSONL journal with write ordering, per-record checksums, a minimal anchor (n, sum) outside sessions/ so a durable line is never truncated and a rolled-back journal is JournalCorrupt, torn-last-line rules, single-writer locking with the open order flock, verify!, then appends, fsync failure handling and crash tests by fault injection at the write layer (no HMAC chain or blob encryption in v1, D-0005, D-0006). Acceptance criteria: design, Plan, S9.

### S10: Recovery and divergence detection
status: todo
purpose: recover! by full replay, divergence detection (effects, outcome, output digests, world-view digest) with fail-stop, needs resolution with the core's exit and a resolve CLI, pending effects and approvals defined so recovery never writes a record twice, and an adversarial corpus with zero silent false matches outside the documented residual of G3 (D-0006). Acceptance criteria: design, Plan, S10.

### S11: Policy and approvals
status: todo
purpose: Simple policy rules (deny > ask > allow) with every outward effect needing approval by default, a blocking approval prompt, and every terminal write sanitized with a terminal reset before each prompt (no label layer or durable approval service in v1, D-0005, D-0006). Acceptance criteria: design, Plan, S11.

### S12: Broker and idempotency
status: todo
purpose: Typed tool manifests with egress defined per method and destinations only from adapter configuration, no redirects followed by the transport or any adapter, host-file adapters confined beneath a configured root, the handle table, idempotency keys so no effect runs twice, "result unknown" effects handed to the person instead of retried, and crash-point tests around each effect (no K0-K6 crash-point matrix or egress library in v1, D-0005, D-0006). Acceptance criteria: design, Plan, S12.

### S13: Budgets
status: todo
purpose: Per-turn and per-session limits on CPU, memory, wall time (without effect and approval time, plus a per-turn effect-time cap) and tokens, enforced by the host, with `NoMemoryError` as an abort; then S3's task set re-run on the full v1 stack with the same metrics (D-0006). Acceptance criteria: design, Plan, S13.
