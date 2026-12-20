# RAX: brief for every agent

RAX (Ruby Agent Execution) gives an LLM agent a real CRuby to think in. From any agent's shell, `rax ruby` runs CRuby
4.0.10 in a persistent session per project; the session survives across agent sessions.
The Ruby runs in a restricted `Ruby::Box` of the host process, on CRuby built from the `rax-box` branch
(docs/design/rax-next.md, box/README.md): it reads and writes the project except `.git/`, has no network and starts
no process; every write is journaled and can be undone. RAX's own loop can also drive a local model over the same
guest.

Design: docs/design/rax-design.md. Measured evidence: docs/design/evidence.md, docs/research/, and the RESULTS files
under experiments/. Read the sections your task names before writing code.
Decisions: `.rax/decisions.rb`, loaded into this project's Ruby session. `rax ruby -e 'Decisions.list'` prints one
line each (id, date, status, what replaced it, headline); `Decisions.lines(/MCP/)` prints only the matching lines of
their texts; `Decisions["D-0026"].text` is one whole; `.replaces` and `.replaced_by` say which decisions replace which,
and in what; `Decisions.search(/re/)`, `.active` and `.all` return decisions, shown one line each. After a change, run
`rax ruby -e 'Decisions.check'`: it checks the project against the decisions that have a rule and prints each
violation. They are fixed constraints: never contradict one; a change of
scope or of a decision needs the person's OK first, and a new one is a `Decisions.add` at the end of that file. The current work is section 8 of docs/design/rax-next.md;
docs/roadmaps/core.md is the earlier plan (C1-C11), done, and the design's section 15 sums it up.

Architecture in one paragraph: the host (`rax host`, trusted Ruby) is one process per project, which every entry
(`rax ruby`, `rax undo`, `rax reset`) reaches over a Unix socket and starts when none runs (D-0026; no MCP server,
D-0027). It owns the per-project store (journal, blobs, snapshots, index, lock, edits) and one guest. The guest is a restricted box with
the project as its grant, budgets of CPU and allocation, and a journal of its writes; a small driver in the box
evaluates each turn in the box's `TOPLEVEL_BINDING` as `turn-NNNN.rb`, and the host talks to it only in JSON strings.
Claude Code's hooks also record the work (prompts, tool calls, compactions) in the store, for `rax work`, `Work` in
the guest and the index a new context gets (docs/design/rax-memory.md). The trust boundary is the box, its gates in C (rax-next 5): the guest, the driver included once LLM code has run, is
untrusted. Restore loads the session's last box image (`Ruby::Box::Image`) into a new box; no turn is run again.

What good work looks like here:
- Ruby 4.0.x as pinned in `.ruby-version`; standard library and bundled gems only unless the spec adds a dependency.
  No Rails, no ActiveSupport.
- Small and direct. Prefer `Data` value objects and explicit interfaces; no speculative abstractions.
- Tests are minitest under `test/`, run by `make verify`. They never call a real LLM or the network and never touch
  the person's real store; use temp dirs and scripted models. Containment tests launch real guests.
- The host never evaluates, `Marshal.load`s, `send`s or opens paths from anything the guest produced; guest frames are
  size-capped JSON treated as data.
- Containment fails closed: no unsandboxed fallback, no switch that turns it off.
- macOS behaviour is verified on macOS (the GitHub Actions workflow), never inferred from Linux.
- State files are written atomically (temp file, fsync, rename, directory fsync).
- Everything in the repository is English: code, identifiers, interface text, logs, docs and commit messages.
- Never weaken or skip tests, the verify entrypoint or the containment suite.

For reviewers:
- A blocking finding needs a concrete failing scenario inside the spec's input domain, and how to reproduce it.
- Containment findings are blocking when they give guest code a path to anything outside the project and the Ruby
  install (read), outside the project or into `.git/` (write), to the network, to a process, or into the host or
  another box; cite the design section.
- Inputs the spec lists as out of scope, unlikely pathological values, style and taste are minor, never blocking.
- Prefer one precise finding with evidence over many speculative ones.
