---
name: core-later
goal: Parts of the RAX design held back from v1 (D-0005, D-0006). None starts before core/S3's measurements; each comes back only if those measurements or a real need call for it, and is then re-specified against the design at that time, meeting the requirements docs/design/rax-design.md section 14.1 lists for it.
---
## Steps

### S1: Toolchain helper
status: todo
purpose: The epoch-pinned helper process inside the sandbox doing intake (code digest, code shape, warnings). v1 records only the code's byte digest. Inherited requirements: design 14.1, S1.

### S2: Further pins, dialects and a richer world view
status: todo
purpose: Pins beyond v1's seed, clock, entropy and address-free inspect (deterministic String#hash), refinement dialects, LLM-facing diagnostics beyond Ruby's own, and world-view details beyond v1's (element classes, byte sizes, definition turns, opt-in user inspect). Inherited requirements: design 14.1, S2.

### S3: Journal integrity and encryption
status: todo
purpose: Hash chain + HMAC for the journal, a writer-generation anchor with fencing and its `writer_begin` record (v1 has only the (n, sum) anchor), and encrypted blobs. Inherited requirements: design 14.1, S3.

### S4: Label layer and durable approvals
status: todo
purpose: The fixed label layer over policy, labels as a journal projection, and approvals that survive restarts (PARKED and resume). Inherited requirements: design 14.1, S4.

### S5: Crash-point matrix and egress library
status: todo
purpose: The five effect classes across crash points K0-K6, and the egress library (URL decomposition, resolver checks, redirect re-evaluation, SSRF defences) that D-0006 left out of v1. Inherited requirements: design 14.1, S5.

### S6: Daemon
status: todo
purpose: rax-daemon supervising session workers, with shared rate limits and a cost ledger. v1 runs one session per process. Inherited requirements: design 14.1, S6.

### S7: Production LLM loop and context
status: todo
purpose: Rate limits, pricing, model fallback, compaction, the context assembler with cache breakpoints, ask_user, and a task corpus of 50+. Inherited requirements: design 14.1, S7.

### S8: OpenAI-compatible provider adapter
status: todo
purpose: One adapter for the OpenAI-compatible Chat Completions API on the shared transport, reaching OpenAI, Gemini and local servers (D-0004). Inherited requirements: design 14.1, S8.

### S9: AgentDojo evaluation
status: todo
purpose: Attack success rate with and without the label layer and the LLM-side mitigations M1-M5; M5's light-model screening and its setting are built here (v1 has neither). Inherited requirements: design 14.1, S9.

### S10: Skills
status: todo
purpose: Skill registry and lifecycle with provenance, verification, invalidation and revocation. Inherited requirements: design 14.1, S10.

### S11: Pre-production hardening
status: todo
purpose: Dedicated UIDs, the seccomp allowlist, the egress proxy process, MCP adapters with person-declared effect_class, egress and sensitivity, and mlock of secret buffers (v1 does not mlock). Inherited requirements: design 14.1, S11.

### S12: Epoch migration and Ruby 4.1
status: todo
purpose: Shadow replay across epochs with its `epoch_begin` record and the Ruby 4.1 measurements, including the scheduler's fiber_interrupt hook that Ruby 4.1 requires. Inherited requirements: design 14.1, S12.

### S13: Long sessions
status: todo
purpose: Session re-basing and the snapshot evaluation. Inherited requirements: design 14.1, S13.

### S14: ISeq cache evaluation
status: todo
purpose: Measure the ISeq cache and enable it only above a threshold. Inherited requirements: design 14.1, S14.

### S15: Capability attenuation
status: todo
purpose: attenuate as an effect, grants with parent, scope and expires_at, `cap_revoke`, the scope in the canonical request's scope_digest, and singleton-class narrowing of proxies (D-0006). v1's caps only hands out configured handles. Inherited requirements: design 14.1, S15.

### S16: Observability
status: todo
purpose: Structured JSON logs without values, OpenTelemetry metrics with the GenAI semantic conventions (latencies incl. time to first token and fsync, freeze/thaw, cache hit rate, approval wait), task metrics from journals, and a read-only `rax journal verify <sid>` audit CLI. Inherited requirements: design 14.1, S16.
