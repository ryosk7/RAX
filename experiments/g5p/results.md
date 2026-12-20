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

## One session, a shell entry: G5' holds in both (D-0026)

`rax ruby -e '...'` from the agent's shell reaches the project's session through its host; `rax setup codex` and
`rax setup claude` write the one setting that lets it run without a prompt (and outside the agent's sandbox) and a
short section of AGENTS.md or CLAUDE.md. Same tasks, 3 repeats each; raw lines `results/codex-rax-shell.jsonl`,
`results/claude-opus-rax-shell.jsonl` (the Claude Code arm gets the CLAUDE.md lines as `--append-system-prompt`).

Codex 0.174.0, default model:

| arm | success | turns | uncached input | total tokens | against plain |
|---|---|---|---|---|---|
| plain | 18/18 | 40 | 414,311 | 1,239,400 | - |
| rax-noskill (MCP server only) | 18/18 | 47 | 336,953 | 1,557,125 | +25.6% |
| rax-shell (`rax ruby`) | 18/18 | 34 | 326,747 | 1,090,349 | **-12.0%** |

By task: m1 -33.8%, m2 -10.8%, m3 +11.0%, m4 +1.2%, m5 +5.1%, m6 -36.5%. Codex did each task in one `rax ruby` call
(two in two runs), in the same shell step it uses without RAX, so the turns stopped growing; m3 to m5 stay near plain.

Claude Code, Opus 5.5:

| arm | success | turns | ruby turns | total tokens | cost (USD) | against plain |
|---|---|---|---|---|---|---|
| plain | 18/18 | 74 | 0 | 1,740,891 | 2.22 | - |
| rax (plugin, MCP ruby tool) | 18/18 | 64 | 43 | 1,461,324 | 1.75 | -16.1% tokens, -21.3% cost |
| rax-shell (`rax ruby`) | 18/18 | 54 | 20 | 1,176,821 | 1.48 | **-32.4% tokens, -33.3% cost** |

By task against plain: m1 +12.1% (two of three runs did not use `rax ruby`), m2 -29.4%, m3 -7.1% (no run used it),
m4 -52.3%, m5 -48.0%, m6 -55.0%.

So G5' holds in both agents with the shell entry: equal success with fewer tokens. The plain and MCP arms were run
earlier the same day with the same models and settings, not interleaved with these. Two runs of each tool were
tried first (`results/*-rax-shell-probe.jsonl`). The first Claude Code probes failed because the runner passed an empty
`--disallowedTools`, which took the next argument; they were dropped and the runner fixed. Sixteen Codex runs that
stopped at the plan's usage limit before the model ran were dropped too; the runner now stops there instead.

## Spend

Claude Code: 3.97 USD reported for the 36 counted runs, plus 0.23 USD for the smoke run, against the 5-25 USD
estimate. Codex: the ChatGPT plan's usage, 36 runs plus about eight short runs to find how Codex starts plugin
servers (`docs/design/rax-next.md` section 2); then 36 more for the two arms above, plus one smoke run; then 20 for rax-shell (two probes). Claude Code rax-shell:
1.48 USD for 18 runs, 0.18 USD for the two probes, 0.93 USD for the two probes the runner broke.

## The guest's Code queries (Prism), one run each

`Code` in the guest answers from Prism (definitions, calls, constants, comments, a method rename) and the guide names
it (arm `rax-code`, `results/claude-opus-rax-code.jsonl`; Claude Code, Opus 5.5, one run per task, 0.54 USD).
Against the rax-shell runs above (three per task):

| task | rax-shell input | rax-code input | rax-shell cost | rax-code cost |
|---|---|---|---|---|
| m1 rename | 77,260 | 73,295 | 0.104 | 0.128 |
| m2 frozen string line | 65,408 | 67,120 | 0.087 | 0.103 |
| m3 unused settings | 93,584 | 109,669 | 0.089 | 0.098 |
| m4 group files | 41,077 | 41,456 | 0.064 | 0.064 |
| m5 TODO comments | 70,092 | 85,066 | 0.088 | 0.088 |
| m6 three questions | 40,971 | 41,364 | 0.058 | 0.058 |
| per run | 64,732 | 69,661 | 0.082 | 0.090 |

18/18 and 6/6 right. No gain: these tasks are about text (a first line, a key, a comment, file names) more than about
Ruby's structure, and m3 did not call `rax ruby` at all. The runner does not record which calls were made, so whether
m1 used `Code.rename` is not known.

## Two tasks about Ruby's structure, with the calls recorded

`structure.rb` adds two tasks where text is not enough: s1 lists the calls to `encode` that pass keyword arguments
in the standard library (5 calls; 86 lines name `encode`), s2 renames the method `status` to `state` in an app where
`status` is also a writer, a local variable, a parameter, a symbol, a hash key and a string (103 places). The runner
now records Claude Code's tool calls (`steps`), and rax-shell gets the guide without its sentence on `Code`
(`results/claude-opus-structure.jsonl`; Opus 5.5, one run each, 0.53 USD):

| task | arm | right | input | cost (USD) | what it ran |
|---|---|---|---|---|---|
| s1 | rax-shell | yes | 66,669 | 0.115 | a Prism walk, then a check |
| s1 | rax-code | yes | 63,339 | 0.089 | a Prism walk, then the lines |
| s2 | rax-shell | yes | 100,296 | 0.161 | a Prism walk, `cat` of three files, a Prism rename |
| s2 | rax-code | yes | 106,548 | 0.160 | `Code.calls` and grep, `Code.rename`, `git diff` and `ruby -c` |

All four right in four turns or fewer. Without being told, the rax-shell arm wrote its own Prism walk: what does the
work is Prism in the session, not `Code`. With `Code` named, s1 still wrote its own walk, and s2 used `Code.rename`
and then spent the saving on checking it. One run each, so the cost differences are within noise.
