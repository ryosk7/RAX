---
name: core
goal: RAX v1, an LLM agent harness whose harness functions are Ruby language features, with enforcement in a minimal trusted Ruby core and the agent in a sandboxed native CRuby, built to docs/design/rax-design.md (D-0001, D-0002, D-0005). v1 keeps only what the goals G1-G3 and the central hypothesis G7 need; everything else waits in docs/roadmaps/core-later.md for S3's measurements.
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
purpose: An unsandboxed guest, an in-memory broker and fake tools run scripted tasks with a real model, to measure whether the LLM can work through RAX's Ruby API (goal G7). Its results decide the API, the observation format and what of core-later.md comes back (D-0005). Acceptance criteria: design, Plan, S3.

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
purpose: The guest driver, the persistent session (locals, methods and classes survive turns), fd 3/4 framing, the turn state machine with its host checks. Acceptance criteria: design, Plan, S7.

### S8: Effect layer, proxies and scheduler
status: todo
purpose: The Fiber-based effect layer, capability proxies that behave like ordinary Ruby objects, and the deterministic Fiber scheduler for concurrent effects. Acceptance criteria: design, Plan, S8.

### S9: Journal durability
status: todo
purpose: JSONL journal with write ordering, per-record checksums, torn-last-line rules, single-writer locking and fsync failure handling (no HMAC chain, anchors or blob encryption in v1, D-0005). Acceptance criteria: design, Plan, S9.

### S10: Recovery and divergence detection
status: todo
purpose: recover! by full replay, divergence detection with fail-stop, and an adversarial corpus with zero silent false matches. Acceptance criteria: design, Plan, S10.

### S11: Policy and approvals
status: todo
purpose: Simple policy rules (deny > ask > allow) with every outward effect needing approval by default, and a blocking approval prompt (no label layer or durable approval service in v1, D-0005). Acceptance criteria: design, Plan, S11.

### S12: Broker and idempotency
status: todo
purpose: Typed tool manifests, the handle table, idempotency keys so no effect runs twice, and "result unknown" effects handed to the person instead of retried (no K0-K6 crash-point matrix in v1, D-0005). Acceptance criteria: design, Plan, S12.

### S13: Budgets
status: todo
purpose: Per-turn and per-session limits on CPU, memory, wall time and tokens, enforced by the host. Acceptance criteria: design, Plan, S13.
