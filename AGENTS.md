# RAX: brief for every agent (orchestrator, implementers and reviewers)

RAX (Ruby Agent Execution) is an LLM agent harness that runs inside Ruby. A Ruby program owns the agent loop and
calls the LLM as an effect; the LLM acts by writing Ruby, which RAX parses with Prism and interprets as an allowlisted
subset (RAX Script), never `eval`ed. Every effect goes through one Fiber-based handler that authorizes, journals and
replays it.

Design: docs/design/rax-design.md (D-0007, D-0008, D-0009). Its measured evidence is docs/design/evidence.md.
Read the sections your task names before writing code.
Decisions: docs/decisions (one file each). They are fixed constraints: never contradict one; a change of scope or
of a decision needs the person's OK first. Roadmap: docs/roadmaps/core.md; a spec names its step (`core/S3`),
whose content and acceptance criteria are in design section 13 (Plan) under the same step number.

Architecture in one paragraph: one harness process (Ruby, one user, one session) holds the loop, the interpreter, the
effect handler, the adapters, the journal and the vault. The trust boundary is the interpreter: the LLM's code is
data the interpreter walks, and it reaches only RAX values and granted capabilities. Same-VM isolation of real Ruby
does not exist (measured: Ruby::Box, Ractor), so nothing from a snippet ever reaches `eval`, `send` or any reflective
method. Recovery restores the last committed snapshot plus the journal and repeats no external effect.

What good work looks like here:
- Ruby 4.0.x as pinned in `.ruby-version`; standard library and bundled gems only unless the spec adds a
  dependency. No Rails, no ActiveSupport.
- Small and direct. Prefer `Data` value objects and explicit interfaces; no speculative abstractions, no defensive
  code for inputs the spec declares out of scope.
- Tests are minitest under `test/`, run by `make verify`. They never call a real LLM, the network, or real
  user state; use temp dirs, scripted models and loopback fakes.
- Never trust the LLM's output: snippets, model text and every value a snippet computes are attacker input. The
  interpreter is deny-by-default; adding a node type or method is a security change and needs an escape-corpus test.
- Determinism matters: no wall-clock, random or object_id leaks into anything the journal or replay compares; in
  RAX Script, time and entropy are effects (design 5.8).
- State files are written atomically (temp file + rename, fsync where the design says so).
- Everything in the repository is English: code, identifiers, interface text, logs, docs and commit messages.
- Never weaken or skip tests, lint, the verify entrypoint, the escape corpus or the determinism checks.

For reviewers:
- A blocking finding needs a concrete failing scenario inside the spec's input domain, and how to reproduce it.
- Security findings about the interpreter boundary are blocking when they give a snippet a path to a real Ruby
  method or object outside the tables, the vault, the policy, the journal or the host; cite the design section the
  change breaks.
- Inputs the spec lists as out of scope, unlikely pathological values, style and taste are minor, never blocking.
- Prefer one precise finding with evidence over many speculative ones.
