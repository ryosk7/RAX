---
name: core
goal: RAX v1, an LLM agent harness that runs inside Ruby: a Ruby program owns the loop and calls the LLM as an effect; the LLM writes Ruby that RAX parses with Prism and interprets as an allowlisted subset, never eval'd; every effect goes through one Fiber-based handler that authorizes, journals and replays it. Built to docs/design/rax-design.md (D-0007, D-0008, D-0009).
---
## Steps

### S1: Foundation
status: done
purpose: The Ruby toolchain pinned with a `make verify` entrypoint, Rax::CanonicalJSON, session keys, keyed values and the canonical effect request. Acceptance criteria: design, Plan, S1.

### S2: Retire the guest path
status: todo
purpose: Remove the guest-bundle code (tree digest, epoch, epoch bundle) and the provider-specific code of the old S2 (the Anthropic adapter, LLMRequest/LLMResponse, Conversation), keeping the transport, the SSE parser, the journal, the blob store and the Keyed labels (D-0007, D-0008). Acceptance criteria: design, Plan, S2.

### S3: Effects
status: todo
purpose: Rax::Effect, Rax.perform over Fiber, the handler pipeline (validate, canonicalize, replay check, policy hook, journal, adapter), effect classes, replay mode, clock and random effects. Acceptance criteria: design, Plan, S3.

### S4: RAX Script core
status: todo
purpose: The Prism-based interpreter: allowlisted nodes and values, core method tables with size pre-checks, iterators, regexp literals with timeouts, per-turn budgets, Ruby-worded errors with golden tests, the first escape corpus. Acceptance criteria: design, Plan, S4.

### S5: Capabilities, output and concurrency
status: todo
purpose: Tool manifests, capability values and calls as effects, caps and help, puts and finish!, concurrently with a deterministic batch order. Acceptance criteria: design, Plan, S5.

### S6: Session state
status: todo
purpose: def functions, the environment and its snapshot encoding (aliasing, cycles, tagged types), restore, the exact change list and the observation renderer. Acceptance criteria: design, Plan, S6.

### S7: Loop and models
status: todo
purpose: The model interface, scripted and replay models, Rax::Loop, the context layout, and the OpenAI-compatible adapter for a local server. Acceptance criteria: design, Plan, S7.

### S8: Walking skeleton with a local model
status: todo
purpose: Measure the central claim (G6) with a local model: tasks and oracles fixed before any run, a JSON tool-calling baseline on the same model and tools, tokens, turns, success and subset violations. Its results decide the subset's growth and the output format, or the fallback of design section 12. Acceptance criteria: design, Plan, S8.

### S9: Journal durability and recovery
status: todo
purpose: Locking, verify!, the anchor, the torn-line rule, recovery from the last snapshot plus the journal, needs_attention and rax resolve, rax replay, crash tests. Acceptance criteria: design, Plan, S9.

### S10: Policy and approvals
status: todo
purpose: deny > ask > allow rules with defaults, the terminal approval prompt with the sanitizer. Acceptance criteria: design, Plan, S10.

### S11: Budgets and the re-run
status: todo
purpose: Session budgets for tokens, turns and time; S8's tasks re-run on the full stack. Acceptance criteria: design, Plan, S11.
