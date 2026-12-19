# C10 results

2026-12-19, as fixed in `PROTOCOL.md` (D-0019): C9's eleven tasks through `Rax::Loop` with `Rax::Model::ClaudeCode`
on `claude-opus-5-5`, three runs each, against C9's 33 runs of Claude Code alone on the same model.

## Run 1: a RAX defect, then fixed

`results/opus-rax-claude.jsonl`: 31/33, 433,901 tokens, 1.304 USD reported. Both failures (r1 and r2, one run each,
ended by the 20-call budget) came from a RAX defect, not from the model: fd 4 was non-blocking (the host's pipes are),
so the driver's single `syswrite` sent only the first 64 KB of a large reply frame and the host waited for the rest
until the hard time limit. Every turn that kept the fixture's sources in a local was killed this way (35 killed turns
in run 1). The driver now writes frames with `IO#write`, which finishes partial writes; a regression test keeps a 1 MB
value and fails on the old code. The whole arm was then run again.

## Run 2: the result

`results/opus-rax-claude-run2.jsonl`. Tokens are all input (including cache creation and cache reads) plus output.

| task | rax-claude success | tokens | cost USD | plain success | tokens | cost USD |
|---|---|---|---|---|---|---|
| t01-count-open-tickets | 3/3 | 6,839 | 0.025 | 3/3 | 122,107 | 0.168 |
| t02-sum-sales | 3/3 | 13,202 | 0.047 | 3/3 | 184,548 | 0.186 |
| t04-filter-sort-engineers | 3/3 | 17,216 | 0.054 | 3/3 | 184,838 | 0.188 |
| t05-student-averages | 3/3 | 14,589 | 0.064 | 3/3 | 185,768 | 0.203 |
| t06-rename-drafts | 3/3 | 11,631 | 0.047 | 3/3 | 185,998 | 0.197 |
| t08-regional-summary | 3/3 | 19,801 | 0.065 | 3/3 | 186,987 | 0.201 |
| t10-category-totals | 3/3 | 24,458 | 0.100 | 3/3 | 255,236 | 0.266 |
| r1-frozen-literal | 3/3 | 10,197 | 0.034 | 3/3 | 183,511 | 0.183 |
| r2-most-methods | 3/3 | 10,456 | 0.044 | 3/3 | 165,360 | 0.197 |
| r3-net-lines | 3/3 | 7,524 | 0.026 | 3/3 | 204,019 | 0.187 |
| r4-todo-list | 3/3 | 16,950 | 0.081 | 3/3 | 238,275 | 0.338 |
| total | 33/33 | 152,863 | 0.588 | 33/33 | 2,096,647 | 2.315 |

- Criterion 1 holds: equal success (33/33), 92.7% fewer tokens, and 74.6% lower reported cost. Output tokens were
  14,044 against 16,978 (17% fewer); model calls 103 against Claude Code's 100 turns.
- 70 ruby turns: 64 ok, 6 raised an error the model then fixed; none was killed.

## What the comparison measures

It compares two whole harnesses on the same model and tasks. Most of the plain arm's tokens are Claude Code's own
context, about 18,000 to 20,000 tokens read again on every turn; RAX sends about 600 tokens of fixed context. So the
saving comes first from the harness being small (one Ruby session instead of a general tool set), and second from
what Ruby keeps out of the context: the repository tasks read 728 files in one turn and showed the model only counts.
This run does not separate the two.

## Caveats

- The plain arm ran earlier the same day, in the project directory; the rax arm had the files under SCRATCH (the
  guest cannot write the project, D-0017). The prompts differ only in their closing note.
- One model, small tasks, three runs per task.
- Spend for D-0019: 0.005 (V1) + 0.018 (V2) + 0.022 (smoke) + 1.304 (run 1) + 0.588 (run 2) = 1.94 USD reported,
  within the approved 2 to 3 USD.
