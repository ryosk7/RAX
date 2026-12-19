# C10 protocol (fixed before the first run; D-0019)

The loop and model clients this ran were removed with `rax run` (D-0024). To run it again, check out commit
`9a429c8`.

C10 measures G5 with Ruby as the harness: the C9 tasks through RAX's own loop (`rax run`) with Claude as the model,
against Claude Code alone. Does RAX with Claude finish the same tasks with fewer tokens, at no worse success rate?

## Arms

- rax-claude (new): `Rax::Loop` over a fresh `Rax::Session` per run, with `Rax::Model::ClaudeCode` on
  `claude-opus-5-5` (`claude -p` with no tools, no MCP servers, no settings, RAX's system prompt; Claude Code's
  default effort). At most 20 model calls per task.
- plain: C9's 33 runs of Claude Code alone (`experiments/c9/results/opus-plain.jsonl`), not run again.

## Tasks

C9's eleven tasks and oracles (`experiments/c9/tasks.rb`), with one change forced by the design: the guest cannot
write the project (D-0017), so the task's files are placed in the session's SCRATCH directory, the project is empty,
and the closing note of every prompt is "The task's files are under SCRATCH (a Pathname); every path in the task is
relative to SCRATCH. Your final reply, with no ruby block, is your answer." instead of C9's note. The checks read the
files under SCRATCH after the run.

## Metrics per run

Success (every check passes), model calls, total input tokens (including cache creation and cache reads), cached
input, output tokens, the cost `claude -p` reports, the status of every ruby turn, the stop reason, wall seconds.

## Criteria

1. G5 holds with Ruby as the harness if rax-claude succeeds on at least as many of the 33 runs as plain and its total
   tokens (all input + output) are lower.
2. The reported cost is compared too.
3. If rax-claude fails more, the failures are classified (Ruby error not recovered, misread observation, format of
   the reply, budget) before anything is changed.

Caveats fixed in advance: plain ran on another day; the file location differs (project against SCRATCH); one model.
The arm stops itself past 5 USD of reported cost.
