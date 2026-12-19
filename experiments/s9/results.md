# S9 results

Measured on 2026-12-18 under `PROTOCOL.md`; raw lines are in `results/*.jsonl` (the session journals are not kept in
the repository). Each cell shows: success / model calls / input tokens / output tokens.

The subset interpreter these runs measured was removed with the CRuby redesign; `run.rb` and `world.rb` need
commit b9db1f8 to run again.

- `run1-rax`: the conventions as designed.
- `run2-rax`: the same, with an example reply added to the conventions (send-back criterion 2, class "output format").
- `run3-rax`: the full stack after S12 (session budgets) and with `sort!`, `sort_by!` and `reverse!` added to Array.
- `run1-json`, `run2-json`: the baseline, twice. Its second run hit a server error (500, "Failed to parse tool call
  arguments as JSON") on t12. The harness now records that as the arm's failure, and t12 was run again.

| task | run1-rax ok / calls / in / out | run2-rax ok / calls / in / out | run3-rax ok / calls / in / out | run1-json ok / calls / in / out | run2-json ok / calls / in / out |
|---|---|---|---|---|---|
| t01-count-open-tickets | no / 1 / 601 / 7 | yes / 2 / 1580 / 73 | yes / 2 / 1584 / 73 | yes / 2 / 1680 / 53 | yes / 2 / 1680 / 53 |
| t02-sum-sales | no / 1 / 637 / 15 | yes / 2 / 1763 / 120 | yes / 2 / 1761 / 120 | yes / 3 / 2942 / 126 | yes / 3 / 2942 / 126 |
| t03-notes-dedupe-add | no / 1 / 610 / 26 | yes / 2 / 1553 / 61 | yes / 2 / 1555 / 61 | yes / 3 / 2500 / 69 | yes / 3 / 2500 / 69 |
| t04-filter-sort-engineers | no / 1 / 626 / 7 | yes / 3 / 3007 / 255 | yes / 2 / 1795 / 137 | yes / 4 / 3789 / 164 | yes / 4 / 3789 / 164 |
| t05-student-averages | no / 1 / 642 / 23 | no / 2 / 1835 / 481 | no / 2 / 2073 / 287 | yes / 3 / 2825 / 131 | yes / 3 / 2825 / 131 |
| t06-rename-drafts | no / 1 / 619 / 20 | yes / 6 / 6648 / 172 | yes / 6 / 6610 / 172 | yes / 6 / 6536 / 433 | yes / 6 / 6536 / 433 |
| t07-mail-overdue-invoices | no / 1 / 675 / 20 | yes / 4 / 4407 / 197 | yes / 4 / 4425 / 219 | yes / 4 / 4503 / 436 | yes / 4 / 4503 / 436 |
| t08-regional-summary | no / 1 / 660 / 31 | yes / 4 / 3863 / 254 | yes / 4 / 3877 / 253 | yes / 4 / 4136 / 239 | yes / 4 / 4136 / 239 |
| t09-missing-chapter | no / 1 / 662 / 129 | yes / 2 / 1792 / 128 | yes / 2 / 1794 / 128 | yes / 3 / 3022 / 296 | yes / 3 / 3022 / 296 |
| t10-category-totals | no / 1 / 656 / 31 | yes / 4 / 12442 / 358 | yes / 4 / 12440 / 358 | no / 3 / 5224 / 287 | no / 3 / 5224 / 287 |
| t11-todo-digest | no / 1 / 657 / 20 | yes / 2 / 1653 / 201 | yes / 2 / 1653 / 201 | yes / 4 / 3804 / 147 | yes / 4 / 3804 / 147 |
| t12-supplier-reorders | no / 1 / 726 / 43 | yes / 4 / 6187 / 970 | yes / 4 / 6726 / 400 | no / 4 / 7245 / 806 | no / 4 / 7245 / 806 |
| total | 0/12 / 12 / 7771 / 372 | 11/12 / 37 / 46730 / 3270 | 11/12 / 36 / 46293 / 2409 | 10/12 / 43 / 48206 / 3187 | 10/12 / 43 / 48206 / 3187 |

run1-rax: turn statuses {}, outward 0, divergences 0, cached input 6548, seconds 388
  failed t01-count-open-tickets (waiting_user): answer_contains ["4"]
  failed t02-sum-sales (waiting_user): file_equals {"path" => "reports/2026-11-total.txt", "text" => "Total: 1060.18"}; answer_contains ["1060.18"]
  failed t03-notes-dedupe-add (waiting_user): notes_equal ["buy printer paper", "renew domain name", "book meeting room for Friday", "order new badges"]; answer_contains ["4"]
  failed t04-filter-sort-engineers (waiting_user): file_equals {"path" => "engineering.txt", "text" => "Chen Wei: 112000\nGoran Petrov: 105000\nAlice Moreau: 98000\nIvan Ilic: 91500\n; answer_contains ["5"]
  failed t05-student-averages (waiting_user): file_equals {"path" => "averages.csv", "text" => "student,average\nadam,77.3\nleo,74.7\nmia,91.0\nnina,90.0\nzoe,84.7"}; answer_contains ["mia"]
  failed t06-rename-drafts (waiting_user): file_equals {"path" => "drafts/intro.md", "text" => "# Intro\nWelcome to the project.\n"}; file_absent "drafts/intro.txt"; file_equals {"path" => "drafts/setup.md", "text" => "# Setup\nRun the installer, then restart.\n"}; file_absent "drafts/setup.txt"; file_equals {"path" => "drafts/faq.md", "text
  failed t07-mail-overdue-invoices (waiting_user): mail_count 3; mail_sent {"to" => "billing@acme.example", "subject_contains" => "Overdue invoice INV-101", "body_contains" => ["450.00", "2026-12; mail_sent {"to" => "finance@delta.example", "subject_contains" => "Overdue invoice INV-104", "body_contains" => ["312.75", "2026-1; mail_sent {"to" => "in
  failed t08-regional-summary (waiting_user): file_equals {"path" => "summary.md", "text" => "# Regional totals\n- south: 1040\n- north: 910\n- west: 720\n- east: 645\n\nGrand to; answer_contains ["south"]
  failed t09-missing-chapter (waiting_user): file_equals {"path" => "book.txt", "text" => "It was a quiet morning.\nThen the phone rang.\nAnd that was that.\n"}; notes_equal ["missing: chapters/03-twist.txt"]
  failed t10-category-totals (waiting_user): file_equals {"path" => "reports/categories-2026-10.csv", "text" => "category,count,total\ndining,9,471.16\ngroceries,12,869.89\nheal; answer_contains ["5871.57"]
  failed t11-todo-digest (waiting_user): mail_count 1; mail_sent {"to" => "manager@team.example", "subject_contains" => "Open items (3)", "body_contains" => ["send the Q4 budget draft",; notes_equal ["TODO: send the Q4 budget draft", "DONE: book flights to Lisbon", "TODO: review Kim's pull request", "note: printer is ; answer_contains ["3"
  failed t12-supplier-reorders (waiting_user): mail_count 4; mail_sent {"to" => "orders@nordic.example", "subject_contains" => "Reorder request", "body_contains" => ["SKU-303 x 36", "SKU-307 ; mail_sent {"to" => "buy@atlas.example", "subject_contains" => "Reorder request", "body_contains" => ["SKU-304 x 54", "SKU-309 x 39; mail_sent {"to" => "he

run2-rax: turn statuses {"ok" => 31, "error" => 6}, outward 24, divergences 0, cached input 37726, seconds 2598
  failed t05-student-averages (finished): file_equals {"path" => "averages.csv", "text" => "student,average\nadam,77.3\nleo,74.7\nmia,91.0\nnina,90.0\nzoe,84.7"}

run3-rax: turn statuses {"ok" => 34, "error" => 2}, outward 24, divergences 0, cached input 37197, seconds 2100
  failed t05-student-averages (finished): file_equals {"path" => "averages.csv", "text" => "student,average\nadam,77.3\nleo,74.7\nmia,91.0\nnina,90.0\nzoe,84.7"}

run1-json: turn statuses {}, outward 24, divergences 0, cached input 43186, seconds 2506
  failed t10-category-totals (finished): file_equals {"path" => "reports/categories-2026-10.csv", "text" => "category,count,total\ndining,9,471.16\ngroceries,12,869.89\nheal; answer_contains ["5871.57"]
  failed t12-supplier-reorders (finished): answer_contains ["922"]

run2-json: turn statuses {}, outward 24, divergences 0, cached input 43310, seconds 2499
  failed t10-category-totals (finished): file_equals {"path" => "reports/categories-2026-10.csv", "text" => "category,count,total\ndining,9,471.16\ngroceries,12,869.89\nheal; answer_contains ["5871.57"]
  failed t12-supplier-reorders (finished): answer_contains ["922"]

## Reading

- G6 (send-back criterion 1): on the last runs, RAX solved 11 of 12 tasks and JSON tool calling 10 of 12. RAX used
  48,702 tokens against 51,393 (5.2% fewer) and 36 model calls against 43. RAX's single failure was the wrong output
  file name (t05). The baseline's failures were wrong totals over 48 rows (t10) and a wrong grand total (t12), which
  are the tasks where code keeps the data in variables.
- Without the example reply, RAX failed every task on the output format (E30).
- Subset: no turn ended `unsupported`. The missing `sort_by!` caused 3 of run 2's 6 failed turns; after it was added,
  run 3 had 2 failed turns (both model errors).
- Replay: zero divergences over every RAX session journal.
- Caveat: one model, 12 tasks, temperature 0. The baseline's two runs were identical and RAX's nearly so; the token
  margin is small and task-dependent (t10: RAX 12,440 input tokens against 5,224, because RAX's observations carried
  the data).
