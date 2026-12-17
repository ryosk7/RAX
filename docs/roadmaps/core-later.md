---
name: core-later
goal: Parts of the RAX design held back from v1 (D-0005). None starts before core/S3's measurements; each comes back only if those measurements or a real need call for it, and is then re-specified against the design at that time.
---
## Steps

### S1: Toolchain helper
status: todo
purpose: The epoch-pinned helper process inside the sandbox doing intake (code digest, code shape, warnings). v1 records only the code's byte digest.

### S2: Pins, dialects and world view
status: todo
purpose: Determinism pins, refinement dialects, LLM-facing diagnostics beyond Ruby's own, and a world view built without running user-defined methods (S3 keeps the minimal world view it needs).

### S3: Journal integrity and encryption
status: todo
purpose: Hash chain + HMAC + anchors for the journal, and encrypted blobs.

### S4: Label layer and durable approvals
status: todo
purpose: The fixed label layer over policy, labels as a journal projection, and approvals that survive restarts (PARKED and resume).

### S5: Crash-point matrix
status: todo
purpose: The five effect classes across crash points K0-K6 with egress rules and SSRF defences.

### S6: Daemon
status: todo
purpose: rax-daemon supervising session workers, with shared rate limits and a cost ledger. v1 runs one session per process.

### S7: Production LLM loop and context
status: todo
purpose: Rate limits, pricing, model fallback, compaction, the context assembler with cache breakpoints, ask_user, and a task corpus of 50+.

### S8: OpenAI-compatible provider adapter
status: todo
purpose: One adapter for the OpenAI-compatible Chat Completions API on the shared transport, reaching OpenAI, Gemini and local servers (D-0004).

### S9: AgentDojo evaluation
status: todo
purpose: Attack success rate with and without the label layer and the LLM-side mitigations M1-M5.

### S10: Skills
status: todo
purpose: Skill registry and lifecycle with provenance, verification, invalidation and revocation.

### S11: Pre-production hardening
status: todo
purpose: Dedicated UIDs, the seccomp allowlist, the egress proxy process, MCP adapters.

### S12: Epoch migration and Ruby 4.1
status: todo
purpose: Shadow replay across epochs and the Ruby 4.1 measurements.

### S13: Long sessions
status: todo
purpose: Session re-basing and the snapshot evaluation.

### S14: ISeq cache evaluation
status: todo
purpose: Measure the ISeq cache and enable it only above a threshold.
