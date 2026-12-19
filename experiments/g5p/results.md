# G5' results

2026-12-19, as fixed in `PROTOCOL.md` and approved by the person before the runs: six tasks, plain and rax arms,
three runs each, plain and rax alternating per repeat. Claude Code 2.1.352 on `claude-opus-5-5`; Codex 0.174.0 on
its default model. Raw lines: `results/claude-opus-{plain,rax}.jsonl`, `results/codex-{plain,rax}.jsonl` (the `rep`
field is 0 in every line; the repeat is the line's position). Input counts cached input.

| tool | arm | success | turns | ruby turns | input | cached | output | total tokens | reported cost |
|---|---|---|---|---|---|---|---|---|---|
| Claude Code | plain | 18/18 | 74 | 0 | 1,722,082 | 1,529,736 | 18,809 | 1,740,891 | 2.220 USD |
| Claude Code | rax | 18/18 | 64 | 43 | 1,447,242 | 1,296,368 | 14,082 | 1,461,324 | 1.747 USD |
| Codex | plain | 18/18 | 40 | 0 | 1,233,719 | 825,089 | 5,681 | 1,239,400 | - |
| Codex | rax | 18/18 | 68 | 27 | 1,957,640 | 1,585,532 | 7,744 | 1,965,384 | - |

## Claude Code: G5' holds on these tasks

Equal success, 16.1% fewer tokens and 21.3% less reported cost with RAX. Claude used the ruby tool in every rax run.
By task (total tokens): m1 +12.0%, m2 -11.5%, m3 -1.6%, m4 -42.4%, m5 -17.9%, m6 -30.3%. The rename (m1) is the
one task where RAX cost more; the aggregations over 727 files (m4-m6) gained most, as a Ruby call replaces several
Grep, Read and Bash rounds. This is the first measurement where RAX saves tokens inside Claude Code (C9's smaller
tasks cost 6-12% more).

## Codex: G5' does not hold

Equal success, 58.6% more tokens with RAX. Codex's plain arm did every task in one shell command and an answer (2 turns
a task, 40 in all); with RAX it took 4 to 6 turns a task. Its uncached input was lower with RAX (372,108 against
408,630), but each extra turn reads the cached context again; weighting cached input at a tenth, the rax arm still
costs about 8% more. By task: m1 -1.6% (Codex did not use the ruby tool there), m2 +76.5%, m3 +111.3%,
m4 +49.3%, m5 +112.4%, m6 +25.5%.

What to change first, for Codex: the extra turns. Candidates, each to be measured: tell Codex in the server
instructions to do the whole task in one ruby call (as it does with a shell script); check whether it spends a turn
reading the skill file; compare with a Codex arm where the ruby tool is offered without the skill.

## Codex again: the skill costs the turns

What section "Codex" proposed, measured (6 tasks, 3 repeats each, Codex 0.174.0 on its default model; raw lines
`results/codex-rax-noskill.jsonl`, `results/codex-rax-onecall.jsonl`, each with the steps Codex took):

| arm | success | turns | ruby turns | uncached input | total tokens | against plain |
|---|---|---|---|---|---|---|
| plain | 18/18 | 40 | 0 | 408,630 | 1,239,400 | - |
| rax (plugin with the skill, server) | 18/18 | 68 | 27 | 372,108 | 1,965,384 | +58.6% |
| rax-noskill (server only) | 18/18 | 47 | 30 | 331,042 | 1,557,125 | +25.6% |
| rax-onecall (skill, instructions: the whole task in one ruby call) | 18/18 | 64 | 18 | 387,507 | 1,902,938 | +53.5% |

The steps show why: with the skill installed, Codex first finds the skill file (with `find` over `/tmp` and the home
directory, as it is not told the path) and reads it, one to three steps before its first ruby call. Without the skill
it calls the ruby tool at once. Asking for one call in the instructions changed little. By task, without the skill:
m1 +41.4% (the rename, done in four ruby calls where plain used one `sed`), m2 +17.8%, m3 +37.6%, m4 +12.7%,
m5 +47.9%, m6 -9.6%. Its uncached input is the lowest of all arms (-19% against plain); the extra cost is the
cached context read again on each extra turn.

Every arm, plain included, read a skill of the person's own (`~/.agents/skills/`) first: the per-run Codex home does
not keep those out. It is the same in every arm, but it is noise in all of them.

So, for Codex: the README now installs the server alone. G5' still does not hold in Codex (+25.6%); what is left is
Codex making several ruby calls where one shell command did.

## Spend

Claude Code: 3.97 USD reported for the 36 counted runs, plus 0.23 USD for the smoke run, against the 5-25 USD
estimate. Codex: the ChatGPT plan's usage, 36 runs plus about eight short runs to find how Codex starts plugin
servers (`docs/design/rax-next.md` section 2); then 36 more for the two arms above, plus one smoke run.
