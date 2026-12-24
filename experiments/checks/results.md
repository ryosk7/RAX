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

## Faults found in run 1 (fixed before run 2, below)

1. `History.check` matches a heading by its start; it should match the whole line.
2. `Design::REMOVED` lets a doc name a removed path in any sentence; a doc that says the path exists passes.
3. The paths check skips files at the top of the repository and reads step names such as `core/S3` as paths.

## Runs 2 and 3: the faults fixed, two checks added

The same `run.rb` and `key.rb`, with `RUN=run2` and `RUN=run3` (`results/run2`, `results/run3`); the criteria stay.
Changed in the checks before run 2:

- `History.check` matches a heading's whole line.
- A path in `Design::REMOVED` may be named only where the line or the one before says it was removed.
- The paths check reads `Makefile`, `Rakefile`, `Gemfile` and `.ruby-version` in backticks, and skips step names
  such as `core/S3`.
- Added: `state`, a current doc that names a Ruby version other than `.ruby-version`'s, or a CRuby branch other than
  the one `box/build-ruby` builds, on a line that does not place it in the past; and `decisions`, a row of a doc's
  table of decisions that lists what a later decision replaced. Part 2 adds changes of these kinds, and part 3 runs
  them with the decisions as they stood each commit's day.

These rules were written knowing part 1's key, and fitted to give no report on the current docs (`rax-next` is a
doc's name, not a branch; a Rakefile the plan will add; a removal said on the line before). Between runs 2 and 3,
two rules were narrowed after reading part 3's reports of run 2: a version counts only after `Ruby`, `CRuby`, `v`
or `pinned to` (section numbers such as 4.3.1 and a version in a JSON example were read as Rubies), and the docs'
own names (`README.md`, `AGENTS.md`, `CLAUDE.md`) are no longer read as top files (the agent's `CLAUDE.md` was).
So run 3's part 3 is not independent of the checks it measures.

| | run 1 | run 2 | run 3 |
|---|---|---|---|
| part 1, path hunks | 4 of 5 | 5 of 5 | 5 of 5 |
| part 1, prose hunks | 0 of 44 | 6 of 44 | 6 of 44 |
| part 1, all 57 hunks | 4 (7%) | 11 (19%) | 11 (19%) |
| part 2, found (changes that were no frame fields left out) | 179 of 198 | 218 of 218 | 217 of 218 |
| part 2, reports that were not problems | 0 | 0 | 0 |
| part 3, distinct reports | 28 | 52 | 41 |
| part 3, not problems | 4 (14%) | 16 (31%) | 5 (12%) |

- Part 1: the six prose hunks found are versions and branches (10, 11, 17, 18, 25, 56; 18 also by the decisions
  check). The estimate before the run was 13: hunks 7 and 8 are in ruby-core-proposals.md, which is not a current
  doc, and 12 (a commit id not on the branch) needs the CRuby repository, which no check reads.
- Part 2, run 3: the miss is `.ruby-version` moving on while the docs keep 4.1.0: after the narrowing, "pinned to
  master's version, 4.1.0" and "`.ruby-version` is 4.1.0" no longer count as naming a version.
- Part 3, run 3: the five that are not problems are four designs written ahead of their code (`bin/rax` and
  `core/lib/rax/cli.rb` in b9db1f8 and the next commits, `.ruby-version` in the first commit, `rax-master` named as
  done before box/build-ruby built it) and `test/fixtures/openai_compatible`, which today's REMOVED list reads in
  commits where it still existed. The 36 that are problems: the 19 section citations of run 1, D-0008 and D-0020
  listed as binding, removed model clients named as there, Ruby 4.0.10 and `rax-box` named as current after the move
  to master, and the paths of run 1.

Against the criteria, run 3: recall on the checks' kinds is met in part 1 (5 of 5 paths) and part 2 (99.5%); reports
that are not problems are 0 on made drift and 12% over the history, above the 10% fixed, all from docs written
ahead of their code and from a list of today read in the past. Of the real drift of b2b4558, the checks now find 11
of 57; the 44 prose hunks less these 6 stay out of reach, and the 8 moved ones are prevented, not found.
