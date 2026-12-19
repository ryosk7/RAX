# G5' protocol (fixed before the first run; runs only after the person's OK)

G5' (rax-next section 7): multi-step tasks in Claude Code and in Codex succeed at least as often with fewer tokens
with RAX than without it. C9 measured small tasks (2 to 5 turns) and found RAX cost more there; these tasks take
several steps over the same data and edit the project, where a persistent Ruby session should pay off.

## Tasks and oracles (`tasks.rb`)

Each task writes a project, committed in a fresh git repository, and checks the project and the final reply.
Oracles are computed from the same files the run sees; `tasks.rb` was checked against a reference solution.

- m1: rename a method and its 102 call sites across 41 files, leaving a similarly named method alone.
- m2: add the frozen-string-literal comment to the files that lack it, byte for byte, and list them.
- m3: remove the settings no code reads from a YAML file, keeping order, and name them.
- m4: over the 727 `.rb` files of the pinned Ruby's standard library, count `def` lines per top-level group and
  write the ten largest to REPORT.md.
- m5: find TODO and FIXME comments in the same files, write a count per directory to TODO.md, reply the total.
- m6: three questions over the same files in one task.

Every prompt ends with: "Work in the current directory. Your final reply is your answer."

## Setup

- Claude Code: `claude -p PROMPT --output-format json --model MODEL --setting-sources project
  --no-session-persistence`, auto memory and connectors off, the person's own MCP servers disallowed, tools
  Read, Write, Edit, Glob, Grep, Bash; the rax arm adds `--plugin-dir <this repository>` and the ruby and
  ruby_undo tools.
- Codex: `codex exec --json --ephemeral --skip-git-repo-check --sandbox workspace-write` with a fresh `CODEX_HOME`
  per run holding only the person's login; the rax arm installs the plugin and adds the server there as README
  says, with `default_tools_approval_mode = "approve"` (exec mode cannot ask).
- A fresh `$RAX_HOME` per run. Each label stops itself past `G5P_BUDGET_USD` (default 30) of reported cost.

## Metrics per run

Success (every check passes, no error), turns, input tokens (cached included), cached input, output, reported cost
(Claude Code only; Codex runs on the ChatGPT plan and reports none), ruby turns from RAX's journal, seconds.

## Criteria

1. G5' holds for a tool if its rax arm succeeds at least as often as its plain arm and uses fewer total tokens
   (input + output), summed over all runs.
2. Claude Code is also compared by reported cost, since cache reads are cheap.
3. Per task numbers say where RAX helps and where it costs, and what to change first.
