# RAX: brief for every agent

RAX (Ruby Agent Execution) gives an LLM agent a real CRuby to think in. Inside Claude Code, a plugin adds a `ruby`
tool that runs CRuby 4.0.10 in a persistent session per project; the session survives across Claude Code sessions.
The Ruby runs in a separate guest process contained by the OS (bwrap, seccomp and a systemd scope on Linux;
sandbox-exec on macOS): it reads the project, writes only its scratch directory, has no network and starts no
process. RAX's own loop can also drive a local model over the same guest.

Design: docs/design/rax-design.md. Measured evidence: docs/design/evidence.md, docs/research/, and the RESULTS files
under experiments/. Read the sections your task names before writing code.
Decisions: docs/decisions (one file each). They are fixed constraints: never contradict one; a change of scope or of
a decision needs the person's OK first. Roadmap: docs/roadmaps/core.md; its steps (C1-C9) have their content and
acceptance criteria in the design's section 16 under the same name.

Architecture in one paragraph: the host (`rax`, trusted Ruby) is the MCP server or the standalone loop. It owns the
per-project store (journal, blobs, snapshots, index, lock, scratch) and one guest. The guest (CRuby, no JIT,
`--disable-gems`) runs a small driver that evaluates each turn in `TOPLEVEL_BINDING` as `turn-NNNN.rb` and talks
JSON lines over fds 3 and 4. The trust boundary is the process: the guest, the driver included once LLM code has run,
is untrusted. Restore runs the turns' definition statements again and loads a Marshal snapshot inside a new guest.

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
- Containment findings are blocking when they give guest code a path to anything outside the project (read), scratch
  (write) and the Ruby install, to the network, to a process, or into the host; cite the design section.
- Inputs the spec lists as out of scope, unlikely pathological values, style and taste are minor, never blocking.
- Prefer one precise finding with evidence over many speculative ones.
