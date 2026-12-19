# RAX next: CRuby inside Claude Code and Codex, on the way into Ruby

Status: proposed (D-0023). Nothing here is built until the person approves it. Where it conflicts with
`rax-design.md`, this proposal is what the person is asked to approve; the current design stays in force until then.

## 1. What RAX is for

- People keep using Claude Code or Codex as they do now. Inside them, a CRuby session belongs to the project. The
  LLM does its work by writing Ruby there, and the session's state and knowledge persist by Ruby's own mechanisms.
  The result should be more capable and use fewer tokens than the same tool without RAX.
- RAX is shaped to become part of Ruby, as irb did: a gem first, later a bundled or default gem, plus CRuby patches
  proposed upstream where today's CRuby falls short. Every patch has a fallback on stock CRuby, so RAX runs on a
  released Ruby while the patches are discussed.

## 2. What the measurements say, and what follows

- With Ruby as the harness, the same eleven tasks used 92.7% fewer tokens than Claude Code alone [measured: C10].
- As a plugin inside Claude Code, with the tool loaded upfront and used in 22 of 33 runs, they used 12.1% more
  [measured: C9 after D-0022]. Those tasks took 2 to 5 turns. Claude Code's own context, read again each turn, is
  most of the tokens. A ruby call that only replaces one Read or one Grep saves nothing.
- Inside an agent CLI, RAX cannot shrink the CLI's own context. It can only lower tokens in three ways:
  1. **Fewer turns.** One Ruby call does what several tool calls do: search, read, decide, edit, check.
  2. **Smaller results.** The data stays in the session; only the answer comes back.
  3. **No rework.** State and knowledge from earlier turns and sessions are used instead of rediscovered.
- (1) needs Ruby to edit project files. D-0017 forbids that, and D-0021 allows only `.rax/`. Without it, a ruby call
  can at best replace reads, and C9 shows that is not enough. This is decision Q1 in section 9.

## 3. The shape

```
Claude Code / Codex  ── MCP (stdio) ──  rax server (host Ruby)  ── wire ──  guest CRuby (one per project)
   their own tools,                       store, journal,                    the LLM's code runs here;
   their own loop                         containment                        state, knowledge, edits
```

- **One MCP server, two clients.** Claude Code gets it from a plugin, Codex from a plugin or `codex mcp add`. Both
  get a SessionStart hook and a skill. Vendor files are thin packaging. The `rax` gem itself names no vendor.
- **The tools** are `ruby` (loaded upfront where the client allows) and `ruby_reset`. The tool description stays
  short; the model discovers the rest by asking Ruby itself (section 4, "discovery").
- **`rax run`** stops being a product. It stays only as a model-agnostic test harness, or goes; see Q3.

## 4. CRuby's mechanisms as the harness's mechanisms

| harness function | stock CRuby today | with a CRuby patch (section 6) |
|---|---|---|
| action | `eval` in a persistent binding | - |
| tools, skills | methods and modules; the project's own in `.rax/*.rb` | - |
| discovery | reflection: `methods`, `source_location`, `Method#parameters`, comments via Prism; the model asks instead of reading long descriptions | - |
| knowledge | `.rax/*.rb`, loaded from cached ISeqs (`RubyVM::InstructionSequence#to_binary`) | - |
| memory (values) | Marshal snapshots plus re-running definitions (today's store) | P2: a box image, saved and loaded whole |
| checkpoint and rollback of a turn | `Process.fork` before each turn: the child waits as the checkpoint; a failed turn resumes the child, so nothing is replayed (new, to measure) | - |
| what a turn changed | `method_added`, `const_added`, binding diffs | P3: the objects the turn wrote, from the write barrier |
| separating the LLM's code from the harness | separate processes (host and guest) | P4: `Ruby::Box` that Marshal and the ISeq cache support, so the driver and the LLM's code share one process without sharing constants |
| parallel work | `Ractor` for pure computation; fork for the rest | - |
| watching execution | `Thread.handle_interrupt` soft clock; no TracePoint (5.5-19x slower) | P5: per-ISeq event hooks that cost nothing where they are off |
| containment | an outside launcher: bwrap + seccomp (Linux), sandbox-exec (macOS) | P1: Ruby restricts its own process (`Process.restrict`): Landlock + seccomp on Linux, the sandbox API on macOS |
| edits to the project | not allowed (D-0017, D-0021) | Q1: allowed, journaled with pre-images, undoable |

## 5. Safety

- **The boundary stays at the operating system.** An in-VM restriction is not a boundary: Ruby removed `$SAFE` in 3.0
  for this reason. Code in the same VM can reach C extensions and memory, and in-VM hooks can be undone by the code
  they watch (E8). `Ruby::Box` (P4) separates names; it never decides what the code may touch.
- P1 moves the boundary into Ruby's own API without weakening it. The kernel enforces Landlock and seccomp. Once
  `Process.restrict` has run, the process cannot widen it again. This removes the outside launcher, and it is the
  part Ruby itself could ship.
- If Q1 allows edits, every write goes through the journal with the file's previous content. The observation lists
  the files changed, with line counts. `rax undo` restores a turn's writes. `.git/` and paths outside the project
  stay unwritable. The client's own permission prompt for the ruby tool is the person's gate.
- Network and subprocesses stay off. Tests and builds remain the client's own tools.

## 6. CRuby patches

Each patch is a ruby-core proposal with a benchmark and a fallback. They are listed in the order they matter.

- **P1 `Process.restrict`** (Linux Landlock + seccomp; macOS `sandbox_init`, deprecated but still the API
  sandbox-exec uses): a process gives up filesystem write, network and exec rights for itself.
  - Fallback: today's launchers.
  - Risk: the macOS API is private in practice [unverified for upstream].
- **P2 box image**: dump and load all objects reachable from a box's roots, procs and methods included, as one file.
  - Fallback: today's Marshal snapshots and definition re-runs.
  - Risk: large. Procs, bindings and C-extension objects have no portable form.
  - Alternative considered: CRIU (a process image). It is Linux only and usually privileged.
- **P3 write-barrier change tracking**: CRuby already notes old-to-young writes for the GC. A per-turn record of the
  objects written makes "what changed" exact and cheap, with no ObjectSpace walk (X7, X17).
  - Fallback: hooks and binding diffs.
- **P4 Box + Marshal and ISeq support**: make `Ruby::Box` work with Marshal and the ISeq cache (X11).
  - Fallback: two processes.
- **P5 targeted, zero-cost-when-off event hooks**: TracePoint for one ISeq or method, at near-zero cost elsewhere.
  - Fallback: none needed; nothing depends on it at first.
  - Enables: watching what the LLM's code calls, for observations and the journal.
- Building a patched Ruby is a choice of the person running RAX. The gem detects each feature and uses the fallback
  when it is missing.

## 7. Path into Ruby

1. The `rax` gem: the guest driver, the store, the MCP server and `rax` command, under the Ruby license and
   BSD-2-Clause. Its only dependencies are default gems (json, prism).
2. The vendor packaging: a Claude Code plugin and a Codex plugin, outside the gem's core.
3. Patches P1 to P5 as ruby-core feature proposals, each with its measurement.
4. A bundled gem, then a default gem, as irb went. This is the person's and ruby-core's decision; RAX only keeps the
   door open (no vendor names in the core, stock-Ruby fallbacks, the Ruby license).

## 8. Proving the claim

- The new claim (G5'): in Claude Code and in Codex, with RAX, multi-step tasks succeed at least as often with fewer
  tokens than without it.
- The tasks must be ones where turns can be saved:
  - a change across many files
  - a question asked again in a later session
  - a search, then an edit, then a check over the same code
- C9's eleven tasks stay as a control that must not get worse by much.
- The runs spend the person's usage. The task set, the number of runs and the cost are shown first.

## 9. Decisions for the person

- **Q1: may the LLM's Ruby edit project files** (outside `.git/`, journaled, undoable, behind the client's permission
  prompt)? Without it, section 2 says the token claim inside Claude Code and Codex is unlikely to hold.
- **Q2: the safety boundary stays at the OS** (P1 moves it into Ruby's API), and `Ruby::Box` is used to separate
  names, not as the boundary. Is that the intended reading of "improve CRuby by patching it"?
- **Q3: `rax run`**: keep it only as a test harness, or remove it.
- **Q4: order of work.** Proposed:
  1. Codex packaging.
  2. Edits (if Q1 allows them) and the fork checkpoint.
  3. The G5' measurement.
  4. P1, then P3, P4, P2 and P5, each measured.
