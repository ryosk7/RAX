# Long work with an early compaction window, with and without RAX memory

The quality test of `docs/design/rax-memory.md` 8, cut to one task after the first run: the journal task
(commit a74e84e: its parent with the commit's tests; success is `make verify` passing with test/ unchanged). Claude
Code, Opus 5.5, one run per arm (`results/long.jsonl`). Cost is Claude Code's reported API-price figure; the runs
were on a claude.ai subscription.

| arm | success | model calls | compactions | largest call | input tokens | cost (USD) | minutes |
|---|---|---|---|---|---|---|---|
| A: Claude Code's defaults | yes | 27 | 0 | 147,704 | 2,701,696 | 2.70 | 15 |
| B: autoCompactWindow 100,000 | yes | 99 | 14 | 66,759 | 4,925,825 | 12.41 | 44 |
| C: B plus RAX memory | yes | 62 | 6 | 66,437 | 2,927,504 | 5.91 | 29 |

- Every arm succeeded, so quality held; but compacting early made the work longer, not cheaper. B made 3.7 times
  A's calls and spent 1.8 times its input tokens and 4.6 times its cost; C made 2.3 times A's calls, 1.08 times its
  input and 2.2 times its cost. Each compaction is a call at the full size, and after it the agent read again what it
  had lost (B read files 25 times, A 7), and every restart wrote a new cache prefix (cache writes: A 133k, B 699k,
  C 320k tokens).
- RAX memory halved the damage of early compaction (C against B: 37% fewer calls, 41% fewer input tokens, 52% less
  cost, 6 compactions instead of 14), although the agent never ran `rax work`: the index alone did it.
- The replay of `docs/research/where-tokens-go.md` (-56% to -69%) was wrong for this reason: it assumed the work after
  a restart grows as it did without one, plus at most two calls to look again. The agent spent far more than that.
- One run per arm, one task: the direction is clear (B and C both above A), the sizes are not.

The design was withdrawn after this test and its code (the work record, its index, `rax work`, the `--window`
option) removed; arm C of `run.rb` ran on commit 7c9220e and no longer reproduces at later commits.
