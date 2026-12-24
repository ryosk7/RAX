# Do the checks of .rws find problems before a person or a model does?

2026-12-24, `run.rb` at the commit that adds this file, on the box Ruby; no model, no network; the three parts took
under 15 seconds in all. The checks are those of .rws at that commit: `Design.check` (frames, records, commands,
environment variables against the code; the paths the current docs name; the design sections the code cites),
`Evidence.check` and `History.check`. Fixed before the runs: recall of 90% or more on the kinds the checks are for,
and no more than one report in ten that is not a problem. Raw results: `results/part{1,2,3}.json`.

## 1. Real drift: the docs before b2b4558, on the code after it

b2b4558 corrected 57 hunks of the docs, the Makefile and a code comment, found that day by reading and by an agent's
audit (196,361 tokens, 6 minutes, 17 findings). `key.rb` gives each hunk a kind, fixed before the checks were run:

| kind | hunks | reported |
|---|---|---|
| path (a wrong path of the repository) | 5 | 4 |
| moved (a frame, record or command, whose table is now `Design`) | 8 | 0 |
| prose (versions, counts, statuses, behaviour, omissions, wording) | 44 | 0 |

No report fell outside the hunks. So the checks found 4 of the 57 (7%), and 4 of the 5 of their own kind (80%, below
the 90% fixed). The miss (hunk 15) says `core/lib/rws/http_transport.rb` and `sse.rb` are still there; the checks
let a doc name them because `Design::REMOVED` lists them as removed, and it cannot tell a doc that names them as
removed from one that says they exist. That list was written from the corrected docs, so it let through the very
error it was written after.

The 8 moved hunks cannot happen any more in that form: their tables are gone, and the facts are compared with the
code instead. That is prevention, not detection, and holds only while `Design.check` runs.

The 44 prose hunks are out of reach: a sentence that says the host restores the box in the background, or that the
driver sets `Regexp.timeout`, is not a fact the checks hold.

## 2. Made drift: one change at a time to a copy of HEAD

| kind | changes | found | reports |
|---|---|---|---|
| a file a current doc names moved away | 40 | 39 | 96 |
| a frame field renamed in the code | 25 | 23 | 38 |
| a record field renamed in the code | 29 | 29 | 40 |
| a command taken out, added or renamed | 10 | 10 | 12 |
| an environment variable renamed or added | 10 | 10 | 10 |
| a cited design section renumbered | 18 | 18 | 34 |
| a quoted number changed in its source | 44 | 44 | 45 |
| a heading a History attempt rests on renamed | 18 | 0 | 0 |
| a current doc cites evidence that does not exist | 6 | 6 | 6 |

- The two frame misses were the runner's: `what` and `error` on that line are keys of the hashes inside `failed`, not
  frame fields, and the check is right not to report them. Without them: 23 of 23.
- The path miss is `.ruby-version`: the paths check reads only paths under bin, core, agents, test, box, docs,
  experiments, .rws and .github, so a file at the top (`.ruby-version`, `Makefile`) is not checked.
- The heading misses are a fault of `History.check`: it accepts any line that starts with the heading it holds, and
  the change added words at the end. A heading renamed at its start would be found; at its end it is not.
- Every report beyond the first was another line naming the same thing, or the other half of the same change (a
  rename reports the new name as not in the facts and the old as not in the code; a code file moved away also
  removes its frames and records). None was about something else.

So, without the two changes that were no frame fields: 179 of 198 found (90.4%); 179 of 180 outside the heading
fault (99.4%); no report that was not a problem.

## 3. Every commit: the checks that read docs

The paths, sections and citations checks on each of the 233 commits (the design under its earlier name,
rax-design.md, read in place of rws-design.md). 81 commits had reports, 28 distinct:

| report | commits | a problem? |
|---|---|---|
| code citing sections of the design it was rewritten away from (18, at b9db1f8) | 1-2 each | yes: the code was removed in the next commits |
| bin/rax citing design 10.5 (7e9be1f) | 1 | yes |
| test/plugin/host_test.rb, test/plugin/codex_shell_test.rb, test/guest/session_test.rb in the design | 18-34 | yes: from f272f39 and 4d24ecf (2026-12-23 01:44 and 01:54) to b2b4558 (2026-12-24 02:22) |
| core/lib/rax/observation.rb, then core/lib/rws/observation.rb, in ruby-feature.md | 16, 1 | yes, the same |
| `core/S3` in AGENTS.md | 55 | no: a roadmap step's name, not a path |
| test/fixtures/openai_compatible named as removed while it exists | 22 | no: the fixture existed then; today's REMOVED list read the past |
| bin/rax and core/lib/rax/cli.rb in the design | 14, 6 | no: the design of b9db1f8 described a layout to be built |

24 of 28 were problems (4 of 28, 14%, were not: above the 10% fixed). The five paths fixed by b2b4558 stood in the
docs for about 24 hours and were found by reading; the checks report each at the commit that made it.

## Against the criteria

- Recall on the kinds the checks are for: met on made drift outside the heading fault (99.4%); not met on real drift
  (4 of 5) or with the heading fault (90.4%, at the line).
- Reports that are not problems: none on made drift; 4 of 28 over the history, all from two faults of the checks
  (a step name read as a path; a list of today applied to the past) and from a design written ahead of its code.
- Before a person or a model: for what they cover, yes, at no cost, at the commit that makes the drift; the audit
  that found the five paths cost 196,361 tokens a day later. But they cover little of what drifts: 5 of the 57 real
  hunks were of their kinds, and 44 were prose.

## Faults found, not yet fixed

1. `History.check` matches a heading by its start; it should match the whole line.
2. `Design::REMOVED` lets a doc name a removed path in any sentence; a doc that says the path exists passes.
3. The paths check skips files at the top of the repository and reads step names such as `core/S3` as paths.
