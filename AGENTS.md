# rws: brief for contributors and their agents

rws (Ruby Workspace) gives an LLM agent a real CRuby to think in. From any agent's shell, `rws ruby` runs CRuby
(ruby master with rws's box patches) in a persistent session per project; the session survives across agent sessions.
The Ruby runs in a restricted `Ruby::Box` of the host process, on CRuby built from the `rws-master` branch
(docs/design/ruby-core-proposals.md, box/README.md): it reads and writes the project except `.git/`, has no network
and starts no process; every write is journaled and can be undone. rws is built to become a feature of Ruby: CRuby
patches, a gem that ships with Ruby, and outside it what each agent needs (docs/design/rws-design.md 2.1).

Design: docs/design/rws-design.md. Read the sections a change touches before writing code. What is left to build is
in its section 7.

Layout:
- `core/`: layer 2, the session (`RWS`): host, store, guest, driver and the command `core/exe/rws`. It uses only CRuby
  and the standard library, names no agent and formats no text for a model.
- `agents/`: layer 3 (`RWS::Agent`): `rws setup`, the hooks and the observation an agent's model reads. It uses layer
  2 through its public API; layer 2 never requires it (test/core/layers_test.rb).
- `box/`: building the box Ruby and the `Ruby::Box` escape suite.
- `bin/rws`: runs the command on the box Ruby with both lib directories.
- `test/`: minitest, run by `rake test`; `rake box_escapes` runs the escape suite.

Architecture in one paragraph: the host (`rws host`, trusted Ruby) is one process per project, which every entry
(`rws ruby`, `rws undo`, `rws reset`) reaches over a Unix socket and starts when none runs; there is no MCP server. It
owns the per-project store (journal, blobs, snapshots, index, lock, edits) and one guest. The guest is a restricted box
with the project as its grant, budgets of CPU and allocation, and a journal of its writes; a small driver in the box
evaluates each turn in the box's `TOPLEVEL_BINDING` as `turn-NNNN.rb`, and the host talks to it only in JSON strings.
The trust boundary is the box, its gates in C (docs/design/rws-design.md 4): the guest, the driver included once LLM
code has run, is untrusted. Restore loads the session's last box image (`Ruby::Box::Image`) into a new box; no turn is
run again.

What good work looks like here:
- Ruby as pinned in `.ruby-version` (master's version); standard library and bundled gems only; ask before adding a
  dependency. No Rails, no ActiveSupport.
- Small and direct. Prefer `Data` value objects and explicit interfaces; no speculative abstractions.
- Tests never call a real LLM or the network and never touch the user's real store; use temp dirs and scripted
  models. Containment tests launch real guests.
- The host never evaluates, `Marshal.load`s, `send`s or opens paths from anything the guest produced; guest frames are
  size-capped JSON treated as data.
- Containment fails closed: no unsandboxed fallback, no switch that turns it off.
- macOS behaviour is verified on macOS (the GitHub Actions workflow), never inferred from Linux.
- State files are written atomically (temp file, fsync, rename, directory fsync).
- Everything in the repository is English: code, identifiers, interface text, logs, docs and commit messages.
- Never weaken or skip tests or the containment suite.
