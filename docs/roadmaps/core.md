---
name: core
goal: "RAX on CRuby: Claude Code gets a tool that runs real CRuby 4.0.10 in a contained, persistent per-project session, packaged as a plugin; RAX's own loop drives a local model over the same guest. Built to docs/design/rax-design.md (D-0010, D-0011, D-0012, D-0015, D-0016, D-0017). The steps of the previous design (the subset interpreter) are in the git history."
---

All steps are done. Their acceptance criteria were in the design's section 16 of the time (git history); the
current design (`docs/design/rax-design.md`) replaced the guest with `Ruby::Box`, and section 15 sums these steps up.
## Steps

### C1: Retire the interpreter
status: done
purpose: Delete the subset interpreter, its effect handler and their tests; keep CanonicalJSON, the journal, the blob store, the terminal sanitizer and the model adapter; rewrite AGENTS.md. Acceptance criteria: design, Plan, C1.

### C2: Linux guest launcher
status: done
purpose: bwrap, seccomp and a systemd scope around the guest, with the project read-only and scratch writable, a cgroup watchdog, failing closed and the guest's self-report. Acceptance criteria: design, Plan, C2.

### C3: macOS guest launcher
status: done
purpose: sandbox-exec with the deny-default profile, the memory, wall-clock and scratch watchdogs, checked on GitHub Actions macOS runners. Acceptance criteria: design, Plan, C3.

### C4: Driver, wire and turns
status: done
purpose: The guest driver, the JSON-lines wire, output attribution, the soft and hard budgets and kills. Acceptance criteria: design, Plan, C4.

### C5: Observations
status: done
purpose: Syntax check, changes and losses, value rendering and truncation, errors with carets. Acceptance criteria: design, Plan, C5.

### C6: Persistence
status: done
purpose: The per-project store, journal, snapshots, definition statements, restore, lock and ephemeral sessions, reset, the index. Acceptance criteria: design, Plan, C6.

### C7: MCP server and plugin (removed by D-0027)
status: done
purpose: rax mcp, the ruby and ruby_reset tools, the SessionStart hook, the skill, the marketplace and rax doctor. Acceptance criteria: design, Plan, C7.

### C8: The standalone loop on CRuby
status: done
purpose: rax run with a local model over the same guest; S9's tasks again on CRuby against JSON tool calling. Acceptance criteria: design, Plan, C8.

### C9: The measurement in Claude Code
status: done
purpose: Tokens and success with and without the plugin through claude -p, run only after the person's OK on the task set, runs and cost. Acceptance criteria: design, Plan, C9.

### C10: Ruby as the harness, with Claude as the model
status: done
purpose: rax run with claude -p as a tools-free model (D-0019); C9's tasks through it against C9's plain runs. Acceptance criteria: design, Plan, C10.

### C11: Knowledge as Ruby in .rax
status: done
purpose: The guest writes the project's .rax and nothing else in it; every session loads .rax/*.rb (D-0021). Acceptance criteria: design, Plan, C11.
