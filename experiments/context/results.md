# Taking AGENTS.md and CLAUDE.md out of the context: what it could save

2026-12-24, `price.rb`, free: this repository's local Claude Code transcripts, no model called. The question: now
that the project's knowledge is Ruby in .rws, would it pay to take blocks of AGENTS.md and CLAUDE.md, which every
call reads again, out of the context and let the agent look them up when it needs them? Fixed before the run: a paid
test only if the most it could save is well above the spread between runs of one arm (about ten percent,
`docs/design/ruby-behind.md` 4 and 33).

Material: 106 transcripts (35 main sessions, 71 subagents), 6,613 model calls, 532.53 USD at the prices of
ruby-behind.md 32.

```
106 transcripts (71 of subagents), 6615 model calls, 532.74 USD at the prices above

block       line tokens sessions   used  kept USD moved USD     saves  starts with
AGENTS-1       1      7        1      -     0.000         -         -  # rws: brief for every agent
AGENTS-2       3    171        1      1     0.003     0.034    -0.031  rws (Ruby Workspace) gives an LLM agent a real CRuby to think in. From
AGENTS-3      10    410        0      0     0.000     0.000     0.000  Design: docs/design/rws-design.md. What was measured: `rws ruby -e 'Ev
AGENTS-4      26    206        6      3     0.013     0.060    -0.048  Architecture in one paragraph: the host (`rws host`, trusted Ruby) is 
AGENTS-5      34      8       75      -     0.014         -         -  What good work looks like here:
AGENTS-6      35     42        1      1     0.001     0.033    -0.032  - Ruby as pinned in `.ruby-version` (master's version, D-0030); standa
AGENTS-7      37     26       75     17     0.044     0.481    -0.437  - Small and direct. Prefer `Data` value objects and explicit interface
AGENTS-8      38     54       75     58     0.092     1.086    -0.994  - Tests are minitest under `test/`, run by `make verify`. They never c
AGENTS-9      40     39       19      7     0.036     0.199    -0.163  - The host never evaluates, `Marshal.load`s, `send`s or opens paths fr
AGENTS-10     42     21       19      -     0.019         -         -  - Containment fails closed: no unsandboxed fallback, no switch that tu
AGENTS-11     43     24       19      -     0.022         -         -  - macOS behaviour is verified on macOS (the GitHub Actions workflow), 
AGENTS-12     44     21       19      -     0.019         -         -  - State files are written atomically (temp file, fsync, rename, direct
AGENTS-13     45     28       41      -     0.039         -         -  - Everything in the repository is English: code, identifiers, interfac
AGENTS-14     46     20       19      -     0.018         -         -  - Never weaken or skip tests, the verify entrypoint or the containment
AGENTS-15     48      4       75      -     0.007         -         -  For reviewers:
AGENTS-16     49     28       75      -     0.048         -         -  - A blocking finding needs a concrete failing scenario inside the spec
AGENTS-17     50     67       19      3     0.061     0.155    -0.094  - Containment findings are blocking when they give guest code a path t
AGENTS-18     53     29       75      -     0.049         -         -  - Inputs the spec lists as out of scope, unlikely pathological values,
AGENTS-19     54     18       75      -     0.031         -         -  - Prefer one precise finding with evidence over many speculative ones.
CLAUDE-1       4      6        1      -     0.000         -         -  ## Ruby session (rws)
CLAUDE-2       6    238        6      6     0.015     0.099    -0.084  `rws ruby -e 'CODE'` runs Ruby in this project's persistent CRuby sess

kept, all blocks: 0.530 USD (0.10% of the total)
saved by moving the blocks where moving pays: 0.000 USD (0.00%)
kept by the blocks that cannot be judged: 0.266 USD (0.05%)
ceiling, 1820 tokens in every session: 3.95 USD (0.74% of all; 0.58% of the main sessions' 422.84 USD)
```

- Keeping every block costs 0.53 USD over these sessions, 0.10% of the total, counting each block only in the sessions
  after its first commit.
- No block pays to move: in every block that could be judged, the one more call to look it up (it reads the whole
  context again) costs more than the block costs to keep, by 2.5 to 33 times. Blocks used in most sessions (the tests
  rule, AGENTS-8, in 58 of 75) cost most to move.
- The ceiling, every block and the SessionStart summary (1,820 tokens) in every session from the start, taken out at
  no cost of looking up: 3.95 USD, 0.74% of all (0.58% of the main sessions). That is below the spread between runs
  by more than ten times, so no paid test is made.

So the instructions are not where the money goes: what every call reads again is mostly what the session itself
added (tool results and the model's output, ruby-behind.md 21), not the few thousand tokens of the briefs. Moving the
knowledge into Ruby made it checkable (`experiments/checks`), not cheaper to carry; where Ruby saves, it is by doing
the work in one call so that its intermediate results never enter the context (G5').

## What else the context held: the paid runs against plain Claude Code

Read from the transcripts and results files on 2026-12-24, free.

- The paid runs (`claude -p --setting-sources project`, 283 transcripts of experiments/sessions and g5p) loaded none
  of the person's own hooks; their first call read 21,313 to 21,401 tokens: Claude Code's own prompt, tools, its 16
  built-in skills and agent types. Beyond that, only what each experiment set: the hooks of its arm, and, in
  experiments/sessions and arm I of experiments/chains, a CLAUDE.md of `@AGENTS.md` that loaded the AGENTS.md of
  a74e84e (3,269 bytes), written for the orchestrator that built the first steps (its reviewer rules, a spec, step
  names). It was the same in every arm, so it moved no comparison, but every call read it.
- `make verify` was the task's own test in experiments/behind and long (the prompt asks for it); in behind it ran 2.0
  to 2.5 times a run in every arm, and its output was 9% to 26% of what the results cost to carry (in the 103 of 634
  runs whose steps line up with their calls), set by how much of it the agent printed, not by the arm.
- The person's own sessions in this repository read 42,023 to 45,500 tokens at their first call, some 21,000 to
  24,000 more than a paid run: the connectors and MCP servers of the account, their instructions, and the person's
  hooks. That is more than the briefs (1,820 tokens), so `price.rb`'s sessions are not plain Claude Code; its
  conclusion does not change, as it is about the briefs alone.
