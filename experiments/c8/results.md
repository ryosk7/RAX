# C8 results

One run per arm, 2026-12-19, as fixed in `PROTOCOL.md`: S9's twelve tasks, the local llama.cpp server's
`unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_XL`, temperature 0, thinking off, at most 10 model calls and 1024 output tokens
per call. Raw lines: `results/run1-rax.jsonl`, `results/run1-json.jsonl`. No task was excluded.

Each cell: success / model calls / input tokens / output tokens.

| task | RAX (CRuby guest) | JSON tool calling |
|---|---|---|
| t01-count-open-tickets | yes / 3 / 1349 / 58 | yes / 2 / 1680 / 53 |
| t02-sum-sales | yes / 2 / 914 / 120 | yes / 3 / 2942 / 126 |
| t03-notes-dedupe-add | yes / 3 / 1240 / 115 | yes / 3 / 2500 / 69 |
| t04-filter-sort-engineers | yes / 2 / 922 / 184 | yes / 4 / 3789 / 164 |
| t05-student-averages | yes / 3 / 1945 / 307 | yes / 3 / 2825 / 131 |
| t06-rename-drafts | yes / 4 / 1908 / 195 | yes / 6 / 6536 / 433 |
| t07-mail-overdue-invoices | yes / 3 / 2078 / 187 | yes / 4 / 4503 / 436 |
| t08-regional-summary | yes / 5 / 3106 / 299 | yes / 4 / 4136 / 239 |
| t09-missing-chapter | yes / 2 / 973 / 189 | yes / 3 / 3022 / 296 |
| t10-category-totals | no / 5 / 3713 / 460 | no / 3 / 5224 / 287 |
| t11-todo-digest | yes / 3 / 1419 / 136 | yes / 4 / 3804 / 147 |
| t12-supplier-reorders | yes / 2 / 1406 / 502 | no / 4 / 7245 / 806 |
| total | 11/12 / 37 / 20973 / 2752 | 10/12 / 43 / 48206 / 3187 |

## Against the criteria

- Criterion 1 holds: RAX succeeded on 11 tasks against 10, with 23,725 tokens against 51,393 (53.8% fewer) and 37
  model calls against 43. Every RAX turn finished ok; no turn raised or was killed.
- RAX's failure (t10): the per-category lines were all right, but the model appended a `TOTAL,48,5871.57` line the
  task did not ask for. The baseline failed t10 with wrong counts (45 rows read as data out of 48) and t12 with a
  wrong grand total (931 for 922): arithmetic done by the model instead of by code.
- The JSON arm's numbers equal S9's baseline exactly, task by task, so the server behaved the same as in S9.
- Against S9's subset interpreter (48,702 tokens, 11/12), the CRuby guest used about half the tokens. The two runs
  differ in the observation format (design 7.4) and the prompt as well as in the Ruby, so this run does not say
  which of them saved the tokens.

## Caveats

One run per arm on one local model; the margin over the baseline is large here, but S9 showed the server is not
bitwise deterministic across batching. The tasks are small and use only an in-memory world.
