# Fewer model calls: what RAX adds to cut the cost of agent work

Status: tested; no difference shown on long work (`experiments/long/results.md`). It replaces `rax-memory.md` (withdrawn).

## 1. What is known

- The cost of a Claude Code session is three parts, weighted by price: the model's output (its text, thinking and
  the code it writes), cache reads (every call reads the whole context again, at a tenth of the input price) and cache
  writes (what is new in the context, at 1.25 times). In the journal task of `experiments/long/results.md`, arm A:
  output 40%, cache reads 37%, cache writes 24%; new input is under 1%.
- Taking material out of the context costs more than it saves: the agent reads it again (`rax-memory.md`, withdrawn;
  early compaction cost 2.2 to 4.6 times the default). What the agent reads is what it needs: only 6.8% of result
  lines go unused (`docs/research/where-tokens-go.md`).
- Output is the agent's own work. Cutting it means cutting what the CLI does, which is out of bounds.
- What is left is the number of calls. Each call reads the whole context again. In arm A of the journal task the first
  19 of 27 calls only looked (read, searched, listed); had they been one call, the cost would have been 20% lower. That
  is the bound for this task: the material still enters the context once, and the output does not change.
- RAX already has the means: `rax ruby` runs a whole look (read these files, search those, print what matters) in one
  call, and `Code` answers questions about Ruby code from Prism. In G5', Claude with `rax ruby` spent 32% fewer tokens on
  short tasks. It was never measured on long work, nor by cost.

## 2. The design

RAX adds one thing next to the agent's own tools and takes nothing away: `rax ruby`, set up by `rax setup claude`
(the permission rule, the sandbox exclusion, the session-start hook) and the guide that `rax setup` writes into
CLAUDE.md. RAX does not compact, trim, replace or rewrite the context, the tool outputs or the agent's loop. The
agent decides when one Ruby call does the work of several of its own calls.

## 3. The metric

Claude Code's reported cost (`total_cost_usd`) for a task done right, with `modelUsage` stored to check it. Raw input
tokens are not the metric: they count a cache read as much as an output token, at a fiftieth of its price.

## 4. The test

The journal task of `experiments/long/run.rb` (commit a74e84e: its parent with the commit's tests; success is
`make verify` passing with test/ unchanged), Claude Code, Opus 5.5, three runs per arm.

- Arm A: Claude Code's defaults. Its run of 2026-12-20 counts as the first of its three.
- Arm R: what `rax setup claude` writes, with the guide as the system prompt (as G5' rax-code).

Fixed before the runs: R stays the recommended setup only if all three R runs succeed and R's mean cost is below A's
by more than A's spread (its highest run less its lowest). Otherwise the result is "no difference shown", and
`experiments/long/results.md` says so. Also recorded, to explain the result: calls before the first edit, and `rax ruby` calls.
