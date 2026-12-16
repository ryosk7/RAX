# RAX: brief for every agent (orchestrator, implementers and reviewers)

RAX (Ruby Agent Execution) is an LLM agent harness whose harness functions are Ruby language features: Fiber
suspends the agent at effects and approvals, Prism takes in its code, capabilities are Ruby objects, refinements
give per-skill dialects, Binding and objects hold session state. The LLM acts by writing Ruby that runs in a
persistent guest session.

Design: docs/design/rax-design.ja.md (Japanese; version 2.0, peer reviewed). Its evidence is in
docs/design/evidence/. Read the sections your task names before writing code.
Decisions: docs/decisions (one file each). They are fixed constraints: never contradict one; a change of scope or
of a decision needs the person's OK first. Roadmap: docs/roadmaps/core.md; a spec names its step (`core/S3`),
and the step maps to a design stage whose acceptance criteria are in design §16.

Architecture in one paragraph: a minimal trusted core (Ruby, `rax-core`) holds everything that enforces — policy
decisions, secrets, the journal of record, the LLM loop. The agent's code runs in a native CRuby 4.0.x guest
(`rax-guest`) under bubblewrap + seccomp + cgroup v2. Nothing inside the guest is trusted, including the guest
driver: same-VM code can rewrite anything (measured). Version-dependent parsing runs in the epoch-pinned helper
(`rax-helper`), never in the core. Recovery replays the journal; divergence fail-stops.

What good work looks like here:
- Ruby 4.0.x as pinned in `.ruby-version`; standard library and bundled gems only unless the spec adds a
  dependency. No Rails, no ActiveSupport.
- Small and direct. Prefer `Data` value objects and explicit interfaces; no speculative abstractions, no defensive
  code for inputs the spec declares out of scope.
- Tests are minitest under `test/`, run by `make verify`. They never call a real LLM, the network, or real
  user state; use temp dirs and fakes. Tests that need bubblewrap/cgroups skip with a clear reason when the host
  lacks them, and say so in the output.
- Never trust guest output in the core: every frame, path and value from the guest is attacker input.
- Determinism matters: no wall-clock, random or object_id leaks into anything the journal or replay compares.
- State files are written atomically (temp file + rename, fsync where the design says so).
- Code, identifiers, interface text, logs and commit messages are English. Only the design document is Japanese.
- Never weaken or skip tests, lint, the verify entrypoint, the escape-probe suite or the determinism checks.

For reviewers:
- A blocking finding needs a concrete failing scenario inside the spec's input domain, and how to reproduce it.
- Security findings about the guest boundary are blocking when they give guest code a path to the core's
  secrets, policy, journal or the host; cite the design section the change breaks.
- Inputs the spec lists as out of scope, unlikely pathological values, style and taste are minor, never blocking.
- Prefer one precise finding with evidence over many speculative ones.
