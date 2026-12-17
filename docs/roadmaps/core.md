---
name: core
goal: RAX, an LLM agent harness whose harness functions are Ruby language features, with enforcement in a minimal trusted Ruby core and the agent in a sandboxed native CRuby, built to docs/design/rax-design.ja.md (D-0001, D-0002).
---
## Steps

### S1: Foundation
status: todo
purpose: (design stage S0) Repository layout (rax-core, rax-guest, rax-helper, shared protocol definitions), the Ruby toolchain pinned to 4.0.x with a `make verify` entrypoint, Data types, Rax::CanonicalJSON, keyed values, the canonical resource form, the epoch descriptor and the epoch bundle. Acceptance criteria: design §16, stage S0.

### S2: Provider and conversation journal
status: todo
purpose: (design stage S0.5a) Rax::Provider with the Anthropic adapter over the standard library's Net::HTTP and SSE (no provider SDK, D-0003); LLM requests and provider-native responses journaled; the conversation rebuilt by appending, byte-identical. Acceptance criteria: design §16, stage S0.5a.

### S3: Walking skeleton with a real LLM
status: todo
purpose: (design stage S0.5b) An unsandboxed guest, an in-memory broker and fake tools run scripted tasks with a real model, to measure whether the LLM can work through RAX`s Ruby API before the API is fixed (U14 is decided here). Acceptance criteria: design §16, stage S0.5b.

### S4: Sandbox launch
status: todo
purpose: (design stage S1a) Rax::Supervisor spawns the guest under the hardened bubblewrap configuration; host preconditions are checked; the escape-probe regression suite passes. Acceptance criteria: design §16, stage S1a.

### S5: seccomp
status: todo
purpose: (design stage S1b) The v1 denylist with socket/ioctl argument filters and ENOSYS for unknown syscalls, checked against libseccomp. Acceptance criteria: design §16, stage S1b.

### S6: cgroup and termination
status: todo
purpose: (design stage S1c) systemd --user scope, CPUQuota, freeze/thaw, kill, and correct attribution of why a guest ended. Acceptance criteria: design §16, stage S1c.

### S7: Driver and protocol
status: todo
purpose: (design stage S2a) The guest driver, the persistent binding, fd 3/4 framing, the turn state machine with its host checks, and model-based tests of the protocol. Acceptance criteria: design §16, stage S2a.

### S8: Effect layer, proxies and scheduler
status: todo
purpose: (design stage S2b) The Fiber-based effect layer, capability proxies that behave like ordinary Ruby objects, and the deterministic Fiber scheduler for concurrent effects. Acceptance criteria: design §16, stage S2b.

### S9: Pins, dialects, diagnostics and world view
status: todo
purpose: (design stage S2c) Determinism pins, forbidden-operation overrides, refinement dialects usable from snippets, LLM-facing diagnostics, and a world view built without running user-defined methods. Acceptance criteria: design §16, stage S2c.

### S10: Toolchain helper
status: todo
purpose: (design stage S2d) The epoch-pinned helper process inside the sandbox doing intake (code digest, code shape, warnings) so the core never loads Prism. Acceptance criteria: design §16, stage S2d.

### S11: Journal durability
status: todo
purpose: (design stage S3a) Hash chain + HMAC + anchors, blob write ordering, torn-last-line rules, single-writer locking with fencing, fsync failure handling. Acceptance criteria: design §16, stage S3a.

### S12: Recovery and divergence detection
status: todo
purpose: (design stage S3b) recover!, divergence detection with fail-stop, and an adversarial corpus with zero silent false matches. Acceptance criteria: design §16, stage S3b.

### S13: Policy, labels and approvals
status: todo
purpose: (design stage S4a) Policy rule combination (deny > ask > allow), the fixed label layer, labels as a journal projection, and the durable approval service. Acceptance criteria: design §16, stage S4a.

### S14: Broker and crash points
status: todo
purpose: (design stage S4b) Typed manifests, resource identity and the handle table, the five effect classes across crash points K0–K6, dedup, egress rules with SSRF defences. Acceptance criteria: design §16, stage S4b.

### S15: Budgets
status: todo
purpose: (design stage S5) Per-turn CPU via cgroup, disk, stdout, abort and replay-cost limits. Acceptance criteria: design §16, stage S5.

### S16: AgentDojo adapter
status: todo
purpose: (design stage S6) Measure the attack success rate with and without the label layer and the LLM-side mitigations M1–M5. Acceptance criteria: design §16, stage S6.

### S23: OpenAI-compatible provider adapter
status: todo
purpose: (added 2026-12-17, D-0004; comes before S17) A second Rax::Provider adapter for the OpenAI-compatible Chat Completions API on the shared Net::HTTP + SSE transport of S2, so one adapter reaches OpenAI, Gemini and local servers. Raw responses journaled unchanged, as for Anthropic. Claude stays on the native Anthropic adapter (the compatibility layer has no prompt caching or thinking output). Acceptance criteria: the provider contract tests of design §13.4 pass against recorded OpenAI-compatible responses.

### S17: Production LLM loop and context
status: todo
purpose: (design stage S7) Rate limits, pricing, fallback, compaction, the context assembler with cache breakpoints and escaping, ask_user, and a task corpus of 50+. Acceptance criteria: design §16, stage S7.

### S18: Skills
status: todo
purpose: (design stage S8) Skill registry and lifecycle with provenance, verification, invalidation and revocation. Acceptance criteria: design §16, stage S8.

### S19: Pre-production hardening
status: todo
purpose: (design stage S9) Dedicated UIDs, the seccomp allowlist, the egress proxy process, MCP adapters. Acceptance criteria: design §16, stage S9.

### S20: Epoch migration and Ruby 4.1
status: todo
purpose: (design stage S10) Shadow replay across epochs and the Ruby 4.1 measurements. Acceptance criteria: design §16, stage S10.

### S21: Long sessions
status: todo
purpose: (design stage S11) Session re-basing and the snapshot evaluation. Acceptance criteria: design §16, stage S11.

### S22: ISeq cache evaluation
status: todo
purpose: (design stage S12) Measure the ISeq cache and enable it only above the threshold. Acceptance criteria: design §16, stage S12.
