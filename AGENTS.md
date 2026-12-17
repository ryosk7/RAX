# RAX: brief for every agent (orchestrator, implementers and reviewers)

RAX (Ruby Agent Execution) is an LLM agent harness whose harness functions are Ruby language features: Fiber
suspends the agent at effects and approvals, capabilities are Ruby objects, Binding and objects hold session state
(Prism intake and refinement dialects are core-later). The LLM acts by writing Ruby that runs in a persistent guest
session.

Design: docs/design/rax-design.md (the v1 design, D-0005, D-0006). Its measured evidence is docs/design/evidence.md.
Read the sections your task names before writing code.
Decisions: docs/decisions (one file each). They are fixed constraints: never contradict one; a change of scope or
of a decision needs the person's OK first. Roadmap: docs/roadmaps/core.md; a spec names its step (`core/S3`),
whose content and acceptance criteria are in design §13 (Plan) under the same step number.

Architecture in one paragraph: a minimal trusted core (Ruby, `rax-core`) holds everything that enforces — policy
decisions, secrets, the journal of record, the LLM loop. The agent's code runs in a native CRuby 4.0.x guest
(`rax-guest`) under bubblewrap + seccomp + cgroup v2. Nothing inside the guest is trusted, including the guest
driver: same-VM code can rewrite anything (measured). The core never loads Prism. Recovery replays the journal;
divergence fail-stops, and what replay cannot see is listed in design §8.5.

What good work looks like here:
- Ruby 4.0.x as pinned in `.ruby-version`; standard library and bundled gems only unless the spec adds a
  dependency. No Rails, no ActiveSupport.
- Small and direct. Prefer `Data` value objects and explicit interfaces; no speculative abstractions, no defensive
  code for inputs the spec declares out of scope.
- Tests are minitest under `test/`, run by `make verify`. They never call a real LLM, the network, or real
  user state; use temp dirs and fakes. Tests that need bubblewrap/cgroups skip with a clear reason when the host
  lacks them, and say so in the output.
- Never trust guest output in the core: every frame, path and value from the guest is attacker input.
- Determinism matters: no wall-clock, random or object_id leaks into anything the journal or replay compares; in the
  guest, time and entropy go through the pins of design §8.5.
- State files are written atomically (temp file + rename, fsync where the design says so).
- Everything in the repository is English: code, identifiers, interface text, logs, docs and commit messages.
- Never weaken or skip tests, lint, the verify entrypoint, the escape-probe suite or the determinism checks.

For reviewers:
- A blocking finding needs a concrete failing scenario inside the spec's input domain, and how to reproduce it.
- Security findings about the guest boundary are blocking when they give guest code a path to the core's
  secrets, policy, journal or the host; cite the design section the change breaks.
- Inputs the spec lists as out of scope, unlikely pathological values, style and taste are minor, never blocking.
- Prefer one precise finding with evidence over many speculative ones.
