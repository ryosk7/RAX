# rws: brief for every agent

rws (Ruby Workspace) gives an LLM agent a real CRuby to think in. From any agent's shell, `rws ruby` runs CRuby
(ruby master with rws's box patches) in a persistent session per project; the session survives across agent sessions.
The Ruby runs in a restricted `Ruby::Box` of the host process, on CRuby built from the `rws-master` branch
(docs/design/ruby-core-proposals.md, box/README.md): it reads and writes the project except `.git/`, has no network
and starts no process; every write is journaled and can be undone. rws is built to become a feature of Ruby (D-0029):
CRuby patches, a gem that ships with Ruby, and outside it what each agent needs (docs/design/ruby-feature.md).

Design: docs/design/rws-design.md. What was measured: `rws ruby -e 'Evidence.list'` (`Evidence["G5'"]`, `.search(/re/)`;
.rws/evidence.rb indexes docs/design/evidence.md, docs/research/ and experiments/). What was tried and stopped, and
why: `History.list` and `History.lessons` (.rws/history.rb); read them before proposing an idea again. Read the
sections your task names before writing code.
Decisions: `.rws/decisions.rb`, loaded into this project's Ruby session. `rws ruby -e 'Decisions.list'` prints one
line each (id, date, status, what replaced it, headline); `Decisions.lines(/MCP/)` prints only the matching lines of
their texts; `Decisions["D-0026"].text` is one whole; `.replaces` and `.replaced_by` say which decisions replace which,
and in what; `Decisions.search(/re/)`, `.active` and `.all` return decisions, shown one line each. After a change, run
`rws ruby -e 'Decisions.check'`: it checks the project against the decisions that have a rule and prints each
violation. The design's checkable facts (frames, journal records, commands, environment variables) are in
`.rws/design.rb`: `Design.frames`, `.records`, `.commands`, `.env`; after a change also run `rws ruby -e 'Design.check'`,
and `Evidence.check` and `History.check` after a change to the records (D-0034). Decisions are fixed constraints: never contradict one; a change of
scope or of a decision needs the person's OK first, and a new one is a `Decisions.add` at the end of that file.
The plan is docs/design/ruby-feature.md; its order of work (section 8) is done. Section 8 of docs/design/rax-next.md
and docs/roadmaps/core.md (C1-C11) are earlier plans, done.

Architecture in one paragraph: the host (`rws host`, trusted Ruby) is one process per project, which every entry
(`rws ruby`, `rws undo`, `rws reset`) reaches over a Unix socket and starts when none runs (D-0026; no MCP server,
D-0027). It owns the per-project store (journal, blobs, snapshots, index, lock, edits) and one guest. The guest is a restricted box with
the project as its grant, budgets of CPU and allocation, and a journal of its writes; a small driver in the box
evaluates each turn in the box's `TOPLEVEL_BINDING` as `turn-NNNN.rb`, and the host talks to it only in JSON strings.
The trust boundary is the box, its gates in C (rax-next 5): the guest, the driver included once LLM code has run, is
untrusted. Restore loads the session's last box image (`Ruby::Box::Image`) into a new box; no turn is run again.

What good work looks like here:
- Ruby as pinned in `.ruby-version` (master's version, D-0030); standard library and bundled gems only unless the
  spec adds a dependency. No Rails, no ActiveSupport.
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
