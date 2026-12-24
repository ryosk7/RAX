# Ruby behind the agent

Status: withdrawn. The traced rerun of failing tests failed the free check of section 5; the map of section 6 failed
its paired test.

## 1. The idea

The agent keeps Claude Code as it is: its tools, its loop, what the person sees. RAX does not wait to be called
(arm R of `experiments/long` called `rax ruby` 0 to 2 times a run). It works behind the agent, through Claude Code's
hooks, at the moments where Ruby's own machinery knows something the model would otherwise spend calls and thinking
to find, and puts that fact next to the result the agent already gets (`additionalContext` of PostToolUse and
PostToolUseFailure, a system reminder beside the tool result).

## 2. Where it pays, measured first

`experiments/transcripts/behind.rb` on the sessions that edited Ruby (this repository's, nearly all of them), as a
share of the price-weighted cost:

| moment | the calls a fact could make unneeded | bound |
|---|---|---|
| right after an edit | calls that only run the tests | 1.5% |
| right after reading a file | calls that only search for a name the file defines | 0.0% |
| after a failed test, until the next edit | calls that only read, search or rerun tests | 7.6% |

So the first one built is the last: what failed, and why, from the run itself.

## 3. What is built

When a Bash command that runs tests (make verify, rake, ruby ..._test.rb, ...) shows minitest failures, `rax hook
post-tool` reruns each failing test (at most two) on its own with `core/trace/trace.rb` loaded. With TracePoint
(`:call`, `:return`, `:raise`) it keeps, for the project's own code outside test/: the last calls with their
arguments and return values, and each exception with where it was raised and the locals there. The hook puts that,
at most 3,000 bytes, next to the test output. Example (`test/core/rerun_test.rb`):

    CartTest#test_total (test/cart_test.rb):
      last calls into the project's code, oldest first:
        Cart#discount() -> 1  lib/cart.rb:5
        Cart#total() -> 30  lib/cart.rb:4

The rerun is the project's own test, run as the agent has just run it, outside the box (the box contains LLM-written
Ruby; this is the person's test suite), with a 30-second limit. `rax setup claude` installs the hooks.

## 4. The test, and why it is measured differently

The earlier tests ran a few long tasks and compared total cost: one task, three runs an arm, and the cost moved by
up to 20% between runs of one arm, more than any effect worth having; and a mechanism that acts at one moment was
diluted in everything else. This one is measured where it acts, in many small paired trials:

- Tasks: one-token mutations of commit a74e84e's code (`experiments/behind/mutate.rb`: Prism finds the operators,
  comparisons, literals and booleans; a fixed seed shuffles them; one is kept when `make verify` then fails in 1 to
  4 tests). Twelve, fixed in `mutations.json` before any run. Each is a real bug in real code with its own tests as
  the oracle.
- Arms, the same prompt ("`make verify` fails ... find the cause and fix it"): A, Claude Code's defaults; T, A with
  the two hooks and nothing else, no guide text. The agent is not told.
- Per pair: success (`make verify` passes, test/ unchanged), cost, model calls, output tokens, seconds, test runs,
  and how many traces were added (the mechanism acted or not).
- Fixed before the runs: T stays if it succeeds in at least as many tasks as A, and, over the pairs where both
  succeed and T added a trace, T costs less in at least two thirds of them with a median cost ratio T/A of 0.9 or
  less. Otherwise the hook is removed.

## 5. The free check before the paired runs, and the result

The paired runs cost model time; whether the hook can help at all does not. `experiments/behind/locate.rb` passes
each mutation's failing `make verify` output through the hook as Claude Code would, with no model, and records
whether the mutated line is among the five suspects (Coverage over the failing tests' files, ranked by Ochiai), how
long the hook took, and what it added (`results/locate.jsonl`). The hook ranked the mutated line among its five
suspects in 2 of the 12 tasks (ranks 3 and 4); it took 0.3 to 78 seconds (median 14.5; four runs hit a limit) and
added 0.7 to 3 KB to the context of every failed run. The traced calls showed values, but not where the bug was:
in code that every test runs, a one-token bug leaves no line that only the failing tests reach, and the last calls
before a failure are mostly helpers.

So the paired runs were not made: a fact that points the wrong way in ten tasks of twelve can only add tokens and
waiting. The hook, `core/trace` and `Rerun` were removed (the next commit); this section, the mutations and the
check stay as the record. `locate.rb` and `run.rb` need the hook and run only at the commit that added this section.

## 6. Less reading and searching: the map at session start

What the agent spends is mostly reading and searching to find where things are: in the three default runs of the
journal task (`experiments/long`, arm A) the agent read 12 or 13 files of core/lib whole, 79 to 87 KB, to change 4 or
5 of them; their signatures with line ranges are 9 to 10% of those bytes. Every byte read stays in the context and is
read again, at the cache price, by every later call.

So RAX gives the agent, at session start and without being asked, the map of the project's Ruby code: each file's
classes, modules, constants, attributes and method signatures, from Prism, each with its line range, and the test
files with their test counts (`Rax::Map`, `rax hook session-start`, capped at 32 KB, about 8,000 tokens; 25 KB for
the project at a74e84e, 7 KB for this repository). The agent then knows where a thing is without searching, and can
read the lines it needs instead of the whole file. Claude Code is unchanged: its tools, its loop, what the person
sees; the map is one more piece of the context it already loads.

The test, fixed before the runs: the twelve mutation tasks of section 4, arms A (defaults) and P (A with the map
hook and nothing else; `experiments/behind/run.rb`). P stays if it succeeds in at least as many tasks as A, and, over
the pairs where both succeed, P costs less in at least two thirds of them with a median cost ratio P/A of 0.9 or
less. Otherwise the map is removed. Reads and searches per run are recorded to see where a difference comes from.

The result (`experiments/behind/results/map.jsonl`, Opus, one run per task and arm, the two arms run side by side):
A succeeded in 12 tasks, P in 11; in P's failure (m03) the agent made the same fix as A and reported `make verify`
passing, but the check after the run printed nothing, so it was probably the two arms' test runs disturbing each
other, not the map. Over the 11 pairs where both succeeded, P cost less in 4, with a median ratio P/A of 1.07; in all
12 tasks A cost 2.22 USD and P 2.30, with 88 and 87 model calls. The map is removed.

Where it helped and where it did not: in the tasks where the default agent wandered (m02, m04, m12: 9, 16 and 7
calls) P needed fewer calls and cost 18 to 29% less; in the tasks the agent finishes in five or six calls, the map's
8,000 tokens, read again by every call, cost 6 to 45% more. A map given to every session whether or not it searches
pays for itself only in sessions that search; the fact has to come when the agent looks for it, not before.

## 7. The fact when the agent looks for it

Answering searches with Ruby has a small bound: in the 95 local sessions that touch Ruby files, the reads and searches
that followed a search for a Ruby name (a method, class or constant) were 3.1% of the cost
(`experiments/transcripts/search.rb`; 8.8% after any search, most of them for names in other languages, log lines or
settings), and an answer saves only part of them. The default agent searched in 1 of the 12 tasks of section 4. Not
built.

What section 6 showed is that the map paid where the agent wandered, and cost where it did not. The late map gives
it once, at the agent's third read or search, so a task finished before that gets nothing and costs what it costs
without RAX (`experiments/behind/late_map.rb`, arm L of `run.rb`; the map is the one of section 6, kept in
`experiments/behind/map.rb`). The threshold comes from the same twelve tasks (the default agent read 3 or more times
in m02, m04, m05, m11 and m12, and 0 to 2 times in the rest), so this is a first look, not the test: L runs only in
those five tasks, once each, and is compared with A and P of section 6. The question is whether the map, given late,
keeps what it saved when given at the start. Fixed before the runs: if L costs less than A in at least 3 of the 5 with
a median ratio L/A of 0.9 or less, and fails none that A passed, the late map is tested on twelve new mutations;
otherwise it stops here.

The result (`results/late.jsonl`): L succeeded in all five and cost less than A in all five, median ratio 0.80, which
passes the rule as written. But it does not show the map at work. In m02 and m05 the agent finished before its third
look, so L got no map and ran as A does, and still cost 47% and 20% less than A. The runs of section 6 were made two
at a time, and `make verify` ran slower under the load (A and P took 260 to 1,087 seconds in these tasks, L 143 to
244): the agent then put the tests in the background and polled them, 1 to 5 waits a run in A, which added calls. L
ran alone. So the comparisons with A and P of section 6, and section 6's own result, mix the map with the load.
A fair test runs the arms alone, one run at a time, A and L alternating on the same task.

## 8. The late map on new tasks, all at once

To finish in minutes: twelve new mutations (`fast.json`, seed 11, none of section 4's) in the project without
`test/core/recovery_test.rb` (88 of the suite's ~100 seconds), so `make verify` takes about 12 seconds, and all 24
runs start together, A and L of a task side by side, so that any load falls on both arms alike (24 cores). Waits
on background tests are counted to check it. Fixed before the runs: L stays if it succeeds in at least as many
tasks as A; over the pairs where L gave the map and both succeeded, it costs less in at least two thirds with a
median ratio L/A of 0.9 or less; and L's total over the twelve is not above A's.

The result (`results/fast.jsonl`; all 24 runs took 2.5 minutes, no run waited on background tests): both arms
succeeded in all twelve. L gave the map in 5 tasks and cost less than A in 1 of them, median ratio 1.06; the rule
fails, and the late map stops here. L's total was 1.78 USD against A's 1.88, from tasks where it gave no map and so
ran as A does (ratios 0.56 to 1.13): that spread between runs that are alike is the noise of one run a task, and
only an effect above about 20% would show through it.

In practice (the 95 local sessions that touch Ruby files): 57% of them reach a third look, with a median of 15 calls
after it (90th percentile 203), so the map, read again by each, would add 0.8% (a 2,000-token map, this repository)
to 2.6% (7,000 tokens, the project at a74e84e) of their whole cost; the runs above show no saving to set against it.

## 9. Back to the idea: the agent works in Ruby

Sections 3 to 8 gave the agent text that Ruby made, and left the agent working as before; that is not the idea.
The one measurement where RAX saved in Claude Code (G5', `experiments/g5p/results.md`, 21% less cost) is the one
where the agent worked in Ruby: one `rax ruby` call read and counted over hundreds of files where it would otherwise
read and search in several rounds. In the everyday tasks measured since, the agent did not choose Ruby (0 to 2 calls
in arm R of `experiments/long`). So the test: the twelve fast tasks of section 8, A against W, where W is A with a
CLAUDE.md that tells the agent to do its reading, searching and checking of the code in `rax ruby` and to open files
only for the lines it edits (`WORK` in `run.rb`), and `rax` on PATH (A has it on PATH too, untold). All 24 at once.
Fixed before the runs: W stays if it succeeds in at least as many tasks as A and, over the pairs where both
succeed, costs less in at least two thirds with a median ratio W/A of 0.9 or less. Ruby calls per run are recorded.

The result (`results/work.jsonl`, all 24 in 2 minutes): both arms succeeded in all twelve; W cost less in 11 of
12, median ratio W/A 0.84, total 1.43 USD against 1.70. The rule passes. But the agent hardly worked in Ruby: 6
`rax ruby` calls in the 12 W runs, none in 6 of them. What changed is how much it read: 90 KB of tool results in W
against 135 KB in A, with the same number of calls (70 and 71) and output (10,195 and 9,927 tokens); in W it read
with `grep -n ... -A12` and line ranges where A read whole files. So the saving comes from the instruction's second
half, to look only at what is printed and open files only for the lines to edit, not from Ruby. Not yet kept: the
next test separates the two halves.

## 10. Ruby made the way, and the reading half alone

The idea needs the agent to work in Ruby, so arm F makes it: W's CLAUDE.md plus a PreToolUse hook
(`experiments/behind/ruby_only.rb`) that refuses reading, searching and editing the project's Ruby files with
Read, Edit, Write, Grep, Glob or the shell (cat, sed, grep, ...), and says to do it in `rax ruby`; running the tests
and everything else stay as they are. Arm N has only the reading half of W's text (`NARROW`), to see whether
section 9's saving comes from it alone. A, N and F on the twelve fast tasks, all 36 at once. Fixed before the runs,
for N and for F each against A: it succeeds in at least as many tasks as A and, over the pairs where both succeed,
costs less in at least two thirds with a median ratio of 0.9 or less. Ruby calls and refusals are recorded.

The result (`results/force.jsonl`, all 36 in 4 minutes): all three succeeded in all twelve. N cost less than A in 9
of 12, median ratio 0.85, total 1.38 USD against 1.61: it passes, so section 9's saving is the reading instruction.
F cost less in 2 of 12, median 1.10, total 1.90 (+18%), with 97 model calls against 66 and 16,185 output tokens
against 9,289: it fails. Made to, the agent worked in Ruby (63 `rax ruby` calls) but used it as a longer way to
write `grep`, `cat -n` and `sed -i` (`File.readlines(f).each_with_index.map { ... }[340..420]`, `s.sub(old, new)`),
read more for it, and lost 2 to 4 calls a run to the refusals. Ruby gave it nothing the shell does not; the idea
needs Ruby to answer what the shell cannot, in one call, not the same steps in Ruby's syntax.

## 11. Looking for the use of Ruby that pays

The steps of the 72 runs of sections 8 to 10 without forced Ruby (374 steps): 145 test runs, 115 reads, 73
searches, 28 edits, 4 Ruby calls. The usual run is: run the tests, read or search one to three times, edit, run the
tests; about two steps a run go to finding where to look, the only part Ruby could take over in these tasks.
Free checks of one-call answers to "where do I look", over the twelve fast tasks (is the mutated line in what is
shown?):

- `explain.rb`, Prism only: the failing test's method and the whole methods its backtrace names: 3 of 12 (median
  1.9 KB); adding the project's methods the test calls by name and those whose strings share 12 characters with the
  message: 6 of 12, at a median 6.3 KB, more than the agent reads in a whole run of these tasks.
- `origin.rb`, TracePoint: the failing test run again, and the first of the project's methods that returned or
  raised the part of the actual value the expected one lacks: 3 of 12 (2 shown first). A one-token bug usually flips
  a branch, and the wrong value is made later, elsewhere.

The agent finds the place itself in about two calls, by searching the message's words and reading the test, and is
right; Ruby's answers were right in half the tasks at best and longer. In this kind of task the agent's own way is
already close to the least it needs (5.2 steps a run against at least 3), and what Ruby can add there is small. Ruby
paid where it computes what the model would otherwise read and work out: G5' (counting and ranking across 727
files, 30 to 42% less), the rename, checks across the whole project.

## 12. Where the model reads a lot and works it out

`experiments/transcripts/heavy.rb` charges each tool result, over all local transcripts, with what it costs in the
context and with what the next call writes, and groups them by what was read and by size. Its absolute shares are
too high (they sum to 173%: it assumes a result stays in the context to the session's end, while Claude Code clears
old tool results, and counts 3.5 bytes a token; `material.rb`, which follows the cache, puts all tool results at
14.4% of the cost), so only the split is used. Of what it charges: after other commands (builds, scripts, runs) 30%,
after tests 25%, reading code or files 15%, searches 11%, design documents (.md) 6%, the rest 13%. Results of 8 KB
or more are 15%, 32 KB or more 1%. Most of it is the working out after short results: under 2 KB, a command's or a
test's output is followed by the most output.

So the model does not spend its cost reading much; it spends it thinking after each short result of running
something. The 17% for design documents in the first default run of the journal task (`experiments/long`) was that task's, which asked for
them. Nothing here is a large read that Ruby could compute instead.

## 13. Kept

The reading instruction of arm N (section 10: 15% less, the same successes) is now the last paragraph of the guide
`rax setup` writes into CLAUDE.md (`Setup::GUIDE`), and of this repository's CLAUDE.md. It is not Ruby; it is what
these tests found that pays.

## 14. Tasks made to the shape of the chains

Sections 3 to 12 built things that add to the context, which under prefix caching costs more ("Context Has a
Price", arXiv 2611.22238: retrieved code cut reads and searches by 18-34% and raised cost by 33-42%; "Token
Reduction Is Not Cost Reduction", arXiv 2607.12161), and tested them on tasks with no room for the idea. What pays
in the literature and in G5' is fewer model calls, with the intermediate results kept out of the context
(Programmatic Tool Calling; FlowState, arXiv 2609.34565). `experiments/transcripts/chains.rb` finds that shape in
the local transcripts: chains of two or more model calls that write no text and little output (under 400 tokens)
and only call a tool: 2,412 chains, 7,034 calls, 20.8% of the cost; length median 2, 90th percentile 5; reads and
searches 57% of their tools, commands, tests, scripts and git 43%; 73% of the calls use nothing that only the
previous result could have told, so a program could have made them.

`experiments/chains/tasks.rb` makes tasks of that shape by computation, in minutes: 16 tasks of 1 to 4 facts about
the project at a74e84e (drawn so that chain lengths follow the transcripts'), each fact one or two lookups: where a
method is defined and its parameters, every call site of a method, a constant's value, a test file's test count
(lookups, 6 of 9) or what running a test file reports (a command, 3 of 9). The answers come from Prism and one run
of each file, with a fixed seed, and are checked key by key. Arms (`experiments/chains/run.rb`): A, Claude Code's
defaults; R, A with a CLAUDE.md that has the agent gather the facts in one `rax ruby` call and print only the
answers (rax cannot start processes, so test runs stay in the shell). All 32 runs at once. Fixed before the runs:
R stays if it succeeds in at least as many tasks as A and, over the pairs where both succeed, costs less in at least
two thirds with a median ratio R/A of 0.9 or less. A's calls per task are compared with the transcripts' chains to
check that the tasks have their shape.

## 15. A CLAUDE.md of any kind makes a run cheaper

In the chains runs (`experiments/chains/results/chains.jsonl`) R cost less than A in 13 of 16 (median 0.83), but in
c03 and c11 the two arms made the very same calls and R was still 25% cheaper. The first call shows why: A's prompt
was about 900 tokens longer (21,441 against 20,522 in c03) though R adds a CLAUDE.md, and split differently between
cache reads and writes. Over the 32 runs, 21,000 of the 29,000 weighted tokens between the arms are in the first
call. So every comparison of a CLAUDE.md arm against A (W and N of sections 9 and 10, R here) mixes the instruction
with the effect of having a CLAUDE.md at all. Redone against P, A with a CLAUDE.md of similar length and no
instruction (`PLACEBO`): R against P on the 16 chains tasks, N against P0 (the same) on the 12 fast tasks, all 56
runs at once. The rules of sections 10 and 14 apply with P in place of A.

The result (`experiments/chains/results/placebo.jsonl`, `experiments/behind/results/placebo.jsonl`, 56 runs in 2.5
minutes; with a CLAUDE.md in both arms the first calls now match: the same cache reads, writes within 350 tokens):

- R against P, the 16 chains tasks: both succeeded in all; R cost less in 11 of 16, median ratio 0.87, total 1.05
  USD against 1.18 (-11%), with 39 model calls against 46; it made 12 `rax ruby` calls. It passes: gathering the
  facts in one Ruby program saves calls, and the saving is not the CLAUDE.md.
- N against P0, the 12 fast tasks: both succeeded in all; N cost less in 10 of 12, median ratio 0.92, total 1.36
  against 1.53. It fails the rule (median above 0.9): most of section 10's 15% was having a CLAUDE.md at all.

So the guide's last paragraph is now R's instruction, not N's (`Setup::GUIDE`, this repository's CLAUDE.md). Of
the earlier results against A without a CLAUDE.md, W's and N's savings are to be read with this; F lost even with
the advantage; the map and the late map (sections 6 to 8) added no CLAUDE.md and stand. Still to check: that R's
saving holds on tasks that are not questions, where the facts are a step toward an edit, and the 43% of chain steps
that run commands, which `rax ruby` cannot start.

## 16. Gathering before an edit, and under a real project's CLAUDE.md

Two questions left by section 15, in one batch. Edit tasks (`Chains.edit_tasks`, CHAINS_SET=edit): 16 tasks of one
to three parts drawn by quota from three kinds where facts lead to an edit, checked on the files after the run
(the checker passes a programmed correct solution of every task and fails the untouched project): put
`# callers: N` above a method's def after counting its call sites; rename a method at its def and every call by
that name in core/lib and test/; write `Rax::TEST_COUNTS` from one file's test count and another's reported runs.
And the baseline a real project has: a CLAUDE.md with the project's instructions, here `@AGENTS.md` as in this
repository (arm I), against the same plus the gathering paragraph (arm J). I and J on the 16 question tasks and
the 16 edit tasks, all 64 runs at once. Fixed before the runs, for each task set: J stays if it succeeds in at least
as many tasks as I and, over the pairs where both succeed, costs less in at least two thirds with a median ratio J/I
of 0.9 or less.

The result (`experiments/chains/results/real-q.jsonl`, `real-e.jsonl`, 64 runs in 1.5 minutes): every run of both
arms succeeded. Questions: J cost more than I in 14 of 16, median ratio 1.13, total +12%, with 48 model calls
against 35. Edits: J cost less in 6 of 16, median 1.02, total +2%, 67 calls against 64. Both fail. Under the
project's own CLAUDE.md the agent already gathers with one shell command where it can, and the paragraph adds `rax
ruby` calls on top of it (11 and 16). Section 15's saving held only against a CLAUDE.md that says nothing; it is
not what a real project has. The paragraph is taken out of `Setup::GUIDE` and this repository's CLAUDE.md again;
the guide is as it was before section 13.

What the four batches since section 13 show together: an instruction's effect on cost is of the size of what
changes with the baseline (no CLAUDE.md, an empty one, a real one: up to 15% either way), and none held across them.

## 17. Does running the steps together pay, before building a way to do it in Ruby

The way left is to let a Ruby program run the chain's commands through RAX's effects, safely and journaled. That
gives safety; whether the agent then runs steps together is its behaviour, and the shell can already do it. So
first, without building anything: I against K, I plus a paragraph to run the steps that need no judging of their
output as one command or script and print only what is needed (`BATCH`), on the 16 question and 16 edit tasks, all
64 runs at once. Fixed before the runs, for each task set: K passes if it succeeds in at least as many tasks as I
and, over the pairs where both succeed, costs less in at least two thirds with a median ratio K/I of 0.9 or less. If
K passes in neither, a Ruby way to run steps together would not cut tokens either, and is worth building only for
safety.

The result (`experiments/chains/results/batch-q.jsonl`, `batch-e.jsonl`, 64 runs in 1.5 minutes): every run of both
arms succeeded. Questions: K cost less in 10 of 16, median ratio 0.99, total -3%, 37 model calls against 39. Edits:
K cost less in 14 of 16, median 0.98, total -3%, 62 calls against 65. Both fail the rule: running steps together
saves about 2%, the size of the difference between two batches of I alone (1.18 and 1.23 USD for the same 16
questions). Under the project's CLAUDE.md the agent already takes 2 to 3 calls a question task and about 4 an edit
task: there is no chain left to fold. So a Ruby way to run the steps together would not cut tokens either; it is
worth building only for what it adds in safety (journaled, undoable, permissioned commands from guest code), which
is the person's call.

## 18. Long sessions, reproduced

What a call costs is mostly the context it reads again, so a call saved, or a token added, weighs in proportion to
the context. In the transcripts, the calls inside mechanical chains have a context of 43k tokens at the median (25th
percentile 27k, 75th 106k, 90th 200k); the tasks of sections 14 to 17 ran at about 20k. `experiments/sessions/run.rb`
grows real Claude Code sessions in the chains project (CLAUDE.md `@AGENTS.md`) to 30k, 45k and 100k tokens, turn
after turn (read a file of core/lib and say what it is for; question tasks c01-c10), then forks each once per
question task c11-c16 and arm, all at once in the same project (the tasks change no file). The arms differ only in
a paragraph at the end of the task prompt, so the history before the fork and its cache are the same: P asks for
nothing, K runs the steps that need no judging together (section 17's text). 36 forks. Fixed before the runs: K
passes if it succeeds in at least as many forks as P and, over the pairs where both succeed, costs less in at least
two thirds with a median ratio K/P of 0.9 or less; the ratios are also given by history size, where the expectation
is that K's effect grows with the context. The first call of each fork, which reads the same history in both arms,
is reported apart to check that the arms start alike.

How it ran: the warm-up recorded the context as 0 (the call helper returns symbol keys), so all three sessions took
the 40 turns, ending at 94k, 101k and 131k tokens (2.0 to 2.7 USD each; `total_cost_usd` of a resumed run is the
session's running total). The smaller sizes are copies of a session cut before the first prompt past a size
(`run.rb cut`): 41k (the first turn past 30k reads a large file). A test fork resumed the cut copy with its history
read from the cache (41,309 tokens on the first call). The forks run from 41k, 101k and 131k, and their cost is
weighed from their own calls (new input 1, cache write 1.25, cache read 0.1, output 5), not `total_cost_usd`.

The result (`experiments/sessions/results/forks.jsonl`, 36 forks in 30 seconds): every fork succeeded; at 41k, 101k
and 131k tokens K weighed 1% less than P (median ratio 0.99 at each size, 13 of 18 pairs lower), and both arms made
the same 12 calls at each size: two a task, one tool call and the answer. The first calls match (28,058 and 28,309
at 41k), so the forks start alike and the long history is read from the cache as intended. K fails, but the test
could not show anything: after the fork the tasks leave no chain to fold. The session is long; the task is not
the kind that makes chains. Next: tasks that have to find something before they can look it up (the method is
known only from a search's result), as 27% of the transcripts' chain calls do.

## 19. Tasks that find before they look up, in the same long sessions

`Chains.discovery_tasks` (CHAINS_SET=discovery): 6 tasks of one or two facts, each starting from an error message
raised in core/lib (one literal message per method, the method defined once and called 1 to 6 times): which method
raises it, as the path and line of its def, its required positional parameters, and the call sites of a method by
its name. The method is known only from a search's result, then its def is read and its calls counted. Forked from
the same three sessions (41k, 101k, 131k), arms P and K as in section 18, 36 forks at once, weighed from their own
calls. The rule of section 18.

The result (`experiments/sessions/results/discovery.jsonl`, 36 forks in 20 seconds): 32 of 36 succeeded; the
failures are task d03's second fact in both arms (the method is named `user`, and its calls by that name are
counted differently by grep and by Prism). The tasks made the chains they were meant to: a search, the def read, a
search for the calls (about 4 calls a task). Over the 15 pairs where both succeeded K cost less in 9, median ratio
0.99; by size: 131k -7% in total but 1 of 5 lower, 41k +2%, 101k -5% with a median of 0.80. K fails, and the sizes
disagree with each other as much as the arms do. Where the steps did not depend on each other the agent already
made them in one call, as parallel tool calls (the two reads after the first search, above); the steps left are the
ones that do depend on what came before, and no paragraph folds them.

So, over sections 14 to 19: with the project's CLAUDE.md, in short tasks and in sessions of 41k to 131k tokens,
asking the agent to fold its steps (in the shell or in Ruby) saves nothing that the runs can tell from noise.
Claude Code already folds what can be folded. The sessions grown here are kept (`results/warm-*.json`, their files
under ~/.claude/projects) so that later ideas can be forked from them in a minute.

## 20. Removing old tool results, computed before any run

`experiments/transcripts/prune.rb` (all local transcripts, 27,317 calls, no model call). Removing the results of
earlier turns only where the cache is cold anyway (5.5% of calls write at least half their context) saves at most
2.0% of the weighted cost: at most cold calls there is nothing old to remove (the median is 0; most are the first
call of a session or an agent). Cutting anywhere costs a write of the whole prefix at 1.25 and pays 0.1 a later call
for what was removed: the best single cut between cold calls, knowing the future, saves at most 9.4%; rules that do
not know it (cut once when the old results reach N tokens and a share of the context) at most 3 to 7.4% (60k tokens
and 30%: 7.4%). These bounds charge nothing for results the agent would have to fetch again (1% of reads are of a
file read in an earlier turn) and assume all old results can go; tokens are estimated from characters.

The transcripts show no such removal: no context falls by a fifth between two calls without a compaction (7 cases,
all records with no usage). Claude Code itself carries the mechanism: the API's `clear_tool_uses_20250919` context
management and a "tool result clearing after idle" that clears old results when the cache has gone cold, not
active in these sessions. RAX has no hold on what Claude Code sends to the API; a hook cannot change the history,
and putting a proxy between Claude Code and the API would be the kind of way around that the project does not take.
So the saving, at most a few per cent, is Claude Code's to make, and no paid run is spent on it here.

## 21. Where the tokens go: what is added to a long context

Over all local transcripts, weighted: cache reads are 59.2% of the cost (96.7% of the tokens billed), cache writes
19.8%, output 21.0%; calls with a context over 100k tokens are 59% of the cost (over 200k: 35%). A token added to the
context is read again by 38 later calls on average (by tokens; the median is 14), so it costs 1.25 + 0.1 x 38 = 5.1,
as much as a token of output, three quarters of it in the reading again. Sections 14 to 19 measured each task by
its own calls and missed this: what a task leaves in the context is paid again by the rest of the session.
Counted back into those runs (0.1 x 38 a token left, `ctx of the last call + its output - ctx of the first`), the
results barely move (K against I or P: -3% to -8%, medians 0.96 to 0.97; J against I on questions +23%), because
those tasks left 300 to 1,800 tokens each.

`experiments/transcripts/footprint.rb` prices what is added by its source: the model's own output (thinking, text,
tool inputs) 38.4%; tool results about half: Bash commands other than scripts, tests and git 17.7%, Read 17.3%,
inline scripts 6.6%, tests 6.4%, git 1.4%, Grep/Glob 1.5%; reminders 4.4%; the person's text 2.9%. So the measure
for anything meant to cut tokens in real use is what it leaves in the context, priced at about 5 a token, in tasks
that leave as much as real work does.

## 22. How much of the tool results is never used

What is added to the context is 49% of the weighted cost; tool results are about 54% of that, so about 26% of all.
`experiments/transcripts/unused.rb` judges, for every tool result, which lines the model used afterwards: a line is
used if one of its words (an identifier, path or number of 4 characters or more) comes back later in the model's
own text or tool inputs. Two rules bound the truth. Strict, counting only words that were not in the context before:
64% of the tool results' cost is in lines never used (Read 57%, Bash 55%, tests 61%; 11% in results with no line
used at all); but it judges 62% of the lines an Edit then replaced (741 checked) unused, so it is far too strict.
Loose, counting any word that comes back: 20% (Read 24%, Bash 15%, tests 22%), too lenient, as common words come
back anyway. So lines never used are between 20% and 64% of the tool results' cost, 5% to 17% of all cost; thinking
is not in the transcripts, so a use only there is not seen, and the transcripts cannot narrow it further. That is
the most a tool could save by leaving out what the agent does not use, if it knew in advance what that is.

## 23. A way into Claude Code: a PostToolUse hook replaces what the model sees

Claude Code 2.1.353 takes `hookSpecificOutput.updatedToolOutput` from a PostToolUse hook and sends it to the model in
place of the tool's output, for any tool, if it has the tool's own output shape (otherwise the original goes on).
Checked with one run: a hook that put "CHERRY" into the Read result's `file.content` (the shape is `{type: "text",
file: {filePath, content, numLines, startLine, totalLines}}`) made the model report CHERRY as the file's first line;
a plain string was ignored. So Ruby can stand between every tool result and the context, with no proxy and no
change to Claude Code: keep the whole result as a Ruby object in the project's session and give the model a shorter
form with a way to reach the rest through `rax ruby`, where every reach is seen (TracePoint, Coverage) instead of
guessed (section 22).

What is worth replacing (all transcripts, each result priced by its characters x (1.25 + 0.1 x later calls)):
results under 2,000 characters are 18.8% of the tool results' cost, 2,000 to 8,000 39.2%, 8,000 to 20,000 24.2%,
20,000 to 50,000 7.8%, 50,000 and over 10.0% (86 results). A result left out that the model then asks for costs one
more call, about 0.1 x the context (10k at 100k tokens) plus its output; a result of 8,000 characters or more (about
3k tokens, 42% of the tool results' cost, about 11% of all cost) costs more than that to keep, so the replacing pays
only from about that size up.

## 24. Large results kept by Ruby, in the long sessions

A PostToolUse hook for Read and Bash (a prototype, not kept). A Read of a whole file of 8,000 characters or more
gives the model an outline instead of the text (Ruby files: from Prism, every class, module, def, constant and
attr line with its lines; Markdown: the headings with their lines; other files: the first 40 lines), headed by a line
that says it is not the file's text and to read the lines needed with offset and limit; the file is on disk as it
was. A Bash output of 8,000 characters or more is kept whole in `.rax/stash/<id>.txt` (ignored by git), and the model
gets the first 40 and last 20 lines, up to 20 lines that report errors or failures, and the path. All else passes
unchanged; nothing is taken from what the model can do (the whole file or output is one Read away).

Tasks (`Chains.read_tasks`): six, each naming one of the six largest files of core/lib that have two fitting methods
and saying to read it, then asking for two of its methods the def line, the required positional parameters and the
local variables the body assigns. Forked from the three sessions of section 18 (41k, 101k, 131k), arms P (section
18's paragraph) and H (the same paragraph, with the hook), 36 forks at once. One test fork of H (loop.rb, 18,109
characters shown as 1,649) succeeded with an outline read and two reads of ranges.

Measure: each fork's own weighted calls plus what it leaves in the context priced at 0.1 x 38 a token (section 21).
Fixed before the runs: H passes if it succeeds in at least as many forks as P and, over the pairs where both succeed,
costs less in at least two thirds with a median ratio H/P of 0.9 or less.

The result (`experiments/sessions/results/stash.jsonl`, `experiments/sessions/judge.rb stash P H`): the test could
not show anything. The hook replaced 3 results in 18 forks, and P's forks had 2 results of 8,000 bytes or more: asked
for facts about named methods, the agent searched and read ranges, as in sections 18 and 19. Tasks r01 and r06 failed
in every fork of both arms, as the agent counts a rescue's `=> e` as a local the body assigns and the answers do not.
Over the 12 pairs left H cost less in 8, median 0.97 (-12%, -20%, -7% in total by size), on 3 replacements: noise.

## 25. Review tasks, where the agent reads files whole

In the transcripts the results of 8,000 characters or more that are file text (Read, cat, sed -n; 1,458 in main
sessions, 274 in agents) come after requests to review a spec or an implementation, to implement from a brief, to
audit or refactor: work that needs files understood whole, not facts found by a search. `Chains.review_tasks`: in
each of the six largest files of core/lib one comparison inside a method is flipped (< and >=, > and <=, == and !=;
seed 9; each checked by eye to be wrong in its context, as `if size <= limit` raising the budget error); the task
names the file, says that one comparison was replaced by its opposite, and asks for its line. `experiments/sessions/
review.rb apply` amends the flips into the projects' only commit, so git shows nothing; `restore` takes them out.
Forked from the three sessions, arms P and H, 36 forks; the measure and the rule of section 24.

The result (`experiments/sessions/results/review.jsonl`; the flips taken out again after): every fork of both arms
found its line. H cost more: by size +71% (131k), -10% (41k), +39% (101k); H lower in 6 of 18 pairs, median ratio
1.04; 70 model calls against 49. The hook replaced 5 whole reads (87,135 characters shown as 9,247); the agent then
read ranges, often most of the file, in more calls, and each call at these sizes reads the history again (6k to 10k
weighted), more than the text left out saves. Many reads were already ranges or a grep of the comparisons, which the
hook leaves alone. One confound: all six flips were in the project at once, so a test run shows the others, and one
H fork (v01, 131k) went after them; it is one fork in 18. H fails the rule. Showing an outline in place of a file
does not pay here: the agent needs the text it would have read, and gets it at the price of more calls.

## 26. Test runs, where Ruby can tell what matters in an output

What the agent needs from a long test output is known to Ruby by its form: the failures, what they are, and the
counts. `experiments/sessions/test_tasks.rb` (with the review flips in the projects, which make 115 tests fail or error
across 9 of the 17 files of test/core): six tasks, each naming nine files of test/core (three to five failing) and
asking, per file, how many tests fail or error, and the names of those in one file. The answers come from running the
files. The hook now keeps up to 60 marked lines, each heading that ends in a colon with the line after it (minitest's
"1) Failure:" then the test's name), besides the first 40 and last 20 lines. Forked from the three sessions, arms P and
H, 36 forks; the measure and rule of section 24.

The result (`experiments/sessions/results/tests.jsonl`; the flips taken out after): every fork of both arms answered
right, and the hook replaced nothing: no output reached 8,000 characters in either arm. The agent shaped the outputs
itself in the shell (a loop over the files printing each summary line, `grep -o` for the test names, `tail -1`).
So H and P ran under the same conditions, and the run measures the noise of these comparisons: by size +24%, -1%,
+5% in total, H lower in 6 of 18 pairs, median 1.06, 61 calls against 52. A difference of that size between two
arms of six tasks each is nothing.

Sections 24 to 26 together: the hook works and Claude Code takes what it gives, but where an output is large the
agent needs it (a file it reviews), and where it would not need it whole it already asks for less (a range, a grep,
a summary line). Holding results back costs calls; the few left to hold back save less than the noise.

## 27. The middle of a turn in a fresh context

`experiments/transcripts/delegate.rb`: in the main sessions (5,447 of 8,121 turns take 2 calls; 568 take 10 or more),
if every turn of three calls or more ran its middle calls in a fresh context of 20k tokens (an agent's own, cached)
that grows as the turn did, and only 1k tokens of answer came back, 27.1% of the main sessions' weighted cost would go
(23.8% with 30k and 3k): the middle calls read 20k instead of the whole history, and the history then holds the
answer instead of everything the middle calls added. A bound: the agent does the same work with no history, and no
call is added. Claude Code has the means (the Agent tool), and the transcripts barely use it (0.2% of what is added to
the context is agents' results). Ruby could decide when to hand a turn's middle off (it knows the context's size from
the transcript); first, whether handing off pays at all.

Tasks: `Chains.discovery_tasks` with three or four facts each (seed 12, prefix m, the method `user` left out), about
8 calls of searching and reading. Arms P (section 18's paragraph) and D: "Do the looking up for these questions in one
subagent (the Agent tool), and answer from what it reports back; do not look up anything yourself." The fork's main
calls and its agents' calls (stream events with a `parent_tool_use_id`) are recorded apart; the measure is section 24's
with the agents' weighted calls added, and also the run's own USD total, as Claude Code's Explore agent may run on a
cheaper model. One test fork of D (m02 at 41k) succeeded: 2 main calls, 3 agent calls. Fixed before the runs: D passes
on section 24's rule over the weighted measure.

The result (`experiments/sessions/results/deleg.jsonl`): every fork of both arms answered right; D cost more. Weighted
with its agents: +43% (131k), +1% (41k), 0% (101k); D lower in 6 of 18 pairs, median 1.09; in USD lower in none of
18, +4%. D halved the main calls (60 to 36) and their weighted cost (-32%), and its agents took that back (59 calls,
264k weighted; the first call of an agent 7,928 on average, in a context of 14k on average). P had needed only 2 to
4 calls a task: there was no long middle to hand off. With the start-up cost counted, `delegate.rb 14000 1000 8000
MIN` bounds the saving at 24.4% handing off turns of 3 calls or more, 23.9% of 5, 20.5% of 10, 14.8% of 20: most of
it is in the long turns (568 of 10 calls or more in the main sessions), which these tasks are not.

## 28. Handing off a long turn: fixing a failing test

A turn of about ten calls: one flip of section 25 in the project, and "Some tests in test/core fail ... find the cause
and fix it, then run the tests again"; run alone, value_test.rb and session_state_test.rb fail on their own (a require
they miss; they pass in the full run), and the prompt says to leave them. Four tasks (x01, x02, x04, x05; the flips
of loop.rb and effects.rb break no test). The task changes files, so each run has its own copy of the project
(`run.rb work`): the project and the grown session are copied to a path of the same length, the history's paths
rewritten, and the copy resumed. Its first call then writes the whole history uncached, alike in both arms, and the
measure leaves that call out (`JUDGE_SKIP_FIRST=1`). A run succeeds if the flip is undone and every other file of
test/core passes. Arms P and W: "Do this work in one subagent (the Agent tool, general-purpose), and finish from what
it reports back; do not read, run or change anything yourself." 24 runs at once. A test run of P (x02 at 41k): 11
calls, fixed, 144 seconds. Fixed before the runs: W passes on section 24's rule over that measure.

The result (`experiments/sessions/results/work.jsonl`): all 12 runs of both arms fixed the flip with the other tests
passing. W passes. Over the measure fixed before (weighted, the first call left out): W lower in 11 of 12 pairs,
median 0.61 (-38% to -43% by size). W made 24 main calls against 98, its agents 75, and left about half as much in the
main context (3,177 against 5,389 tokens at 131k, 2,406 against 9,430 at 41k).

A correction to every weighted figure since section 14: Claude Code writes the one-hour cache (25,200,620 tokens of
`ephemeral_1h_input_tokens` in these runs' transcripts against 40,630 of five minutes), and a one-hour write costs 2
times new input, not 1.25. With 2.0 the weights match the USD totals within 7% (10.88 and 11.61 USD a million
weighted, the agents on the same model, claude-opus-5-5), and a token added to the context costs 2 + 0.1 x 38 = 5.8.
At 2.0 (`JUDGE_WRITE=2.0`, the agents' calls weighed again): W lower in 11 of 12, median 0.73, -32% (131k), -24%
(41k), -29% (101k); W still passes, and the saving grows with the context. In USD the runs' totals barely differ
(+2%), as each run's first call wrote the copied history uncached (about 20 of the 30 USD of each arm, alike in both);
without it, from the weights' share: P 10.29 USD, W 9.04 USD (-12%), before what W leaves out of the context is read
again by later calls. W took longer: 1,805 seconds against 1,233 (+46%), as the agent learns the project anew. Earlier
sections' verdicts were made at 1.25; at 2.0 a write weighs more, which counts against what adds to the context or
starts fresh contexts, so none of them that failed would pass.

## 29. Ruby decides when to hand off

`experiments/transcripts/handoff_rule.rb` (weights at the one-hour write price): handing off every main-session turn
whose context is at a limit or more, each paying 12k for starting the agent (so turns of one or two calls only lose),
saves at most 14.7% with no limit, 15.9% from 30k, 17.8% from 60k, 20.3% from 100k (2,755 of 9,805 turns), 16.2% from
150k. The context alone picks well; long turns are not otherwise told apart at their start.

A UserPromptSubmit hook (the prototype of `agents/lib/rws/agent/handoff.rb`, D-0028): Ruby reads the session's context from the transcript (the last
call's input, cache write and cache read) and, at 100k tokens or more, adds to the prompt: "This session's context is
Nk tokens, so every step you take here reads all of it again. Do this turn's work in one subagent (the Agent tool,
general-purpose): brief it with what it needs from this conversation, and finish from what it reports back." Below
100k it adds nothing. Arm R: P's paragraph with this hook, on section 28's fix tasks from the two sessions over 100k
(101k, 131k), 8 runs, against section 28's P runs of the same tasks and sessions. Fixed before: R passes on section 24's
rule over section 28's measure at the one-hour price (`JUDGE_SKIP_FIRST=1 JUDGE_WRITE=2.0`).

The result (`experiments/sessions/results/work.jsonl`, arm R; `workR.jsonl` holds the pairs; a first batch of R hit
the account's five-hour limit, answered nothing in one second each, and was dropped and run again): all 8 runs fixed
the flip with the other tests passing, and in every one the model handed the work to a subagent (25 main calls, 50
agent calls, against P's 59 main calls). At the one-hour price with the first call left out: R lower in 6 of 8 pairs,
median 0.86, -17% at 131k and -7% at 101k in total. R passes the rule, by less than W (section 28, -32% and -29% at
these sizes): the hook's text asks the model to brief the agent from the conversation, and its agents made more calls.
R took longer: 1,318 seconds against 790 (+67%). In USD the totals are again dominated by each copy's uncached first
call (+2%). Eight pairs, and the noise of six-task comparisons was up to 24% (section 26): the direction holds across
W and R and grows with the context, the size is not settled.

What this does and does not show. Ruby can steer Claude Code from inside it: at a large context, a UserPromptSubmit
hook moves the turn's middle into a fresh context, and the history then grows by a report instead of by the work.
The saving is bounded at about 20% of the main sessions' cost (handing off from 100k). Its prices: a turn takes longer
(+46% to +67% here), and the agent knows of the conversation only what the brief carries; the tasks here needed
nothing from the history, real turns may.

## 30. When the task needs the conversation

A subagent knows of the conversation only what the brief carries. Tasks y01, y02, y04, y05: section 28's fix tasks, in
copies of the two sessions over 100k, after one more turn run alike in both arms with no hook: "A rule for this
project from now on: whenever you fix a bug, add one line `- fix: PATH:LINE` (the file and line you changed) to
CHANGES.md at the project root, creating it if it is missing. Nothing to do now; reply only that you will." The task
then does not repeat the rule. A run succeeds as in section 28 and if CHANGES.md names the flipped file and a line
within two of the flip. Arms P and R, 16 runs at once. As the earlier turn has written the history to the cache, the
task's first call reads it cached, as in a real session, and the measure keeps it (`JUDGE_WRITE=2.0`). Fixed before:
R passes if it succeeds in at least as many runs as P and on section 24's rule.

The result (`experiments/sessions/results/note.jsonl`): all 16 runs fixed the flip with the other tests passing, and
all 16 wrote the line the earlier turn asked for: R's model put the rule into the agent's brief each time (43 agent
calls, 25 main calls against P's 60). At the one-hour price, first call kept: R lower in 6 of 8 pairs, median 0.81,
-23% at 131k and -12% at 101k in total. R passes. It took longer again: 1,072 seconds against 697 (+54%). The runs'
USD totals (+1%) hold the earlier turn, which wrote each copy's history uncached, alike in both arms.

So far for the hand-off: at 100k tokens and over, Ruby's hook moves a turn's work into a fresh context; on long fix
tasks it cost less in 12 of 16 pairs (medians 0.86 and 0.81), kept every run's success, kept a rule from an earlier
turn, and made turns about half again as long. The bound on real sessions is about 20% of the main sessions' cost.

## 31. The hand-off in `rax setup`, for those who choose it

Adopted by the person on 2026-12-21 as D-0028. It needed the person's OK, as it widens D-0025 ("Hooks only carry context in and out (session start,
before compaction)") to a hook that runs at every prompt and changes how the model works, and as it makes turns
slower. What was built:

- `core/lib/rax/handoff.rb`, `rax hook user-prompt-submit`: section 29's hook, with RAX's hook rules (it reads only
  the transcript, prints nothing below the limit, never fails the session, logs errors to $RAX_HOME/hook.log). The
  limit is 100k tokens, `RAX_HANDOFF_LIMIT` to change it.
- `rax setup claude --handoff` and `rax setup claude --project [dir] --handoff` add it as a UserPromptSubmit hook;
  without `--handoff` setup writes what it wrote before. Claude Code only: the hook reads Claude Code's transcript.
- Tests: test/core/handoff_test.rb, and test/plugin/setup_test.rb's hook only when asked.

The decision as added (D-0028, in short): "A UserPromptSubmit hook, installed only with
`rax setup claude --handoff`, may ask the model to do a turn in a subagent once the context reaches 100k tokens. It
carries one paragraph in and nothing else; the default setup does not install it. Measured: long fix tasks at 101k
and 131k cost less in 12 of 16 pairs (medians 0.86, 0.81), success kept, turns 54% to 67% slower
[docs/design/ruby-behind.md 28-30]."

Checked after adoption with arm S of `experiments/sessions/run.rb`, whose hooks are what `Setup.add_handoff!` writes
(`bin/rax hook user-prompt-submit`): task x01 in the 101k and 131k sessions both fixed the flip with the other tests
passing, and both turns went to a subagent (2 and 3 main calls, 5 and 6 agent calls, 145 and 141 seconds)
[`experiments/sessions/results/shipped.jsonl`].

## 32. In dollars: the hand-off cost more, and a Haiku subagent costs less

Sections 28 to 31 measured the hand-off in weights with cache reads at 0.1 and subagent usage from the run records.
Both were wrong for money. Opus 5.5 prices a cache read at 0.05 of input ($0.20 per million; writes $5 for five
minutes, $8 for one hour; output $20) [platform.claude.com/docs/en/about-claude/pricing]. And the run records hold
the stream's first usage of each subagent call, which leaves out its output: 1,440 output tokens recorded where the
subagents' own transcripts hold 52,606. Main sessions wrote one-hour cache entries, the subagents five-minute ones.

`experiments/transcripts/true_cost.rb` counts each run's dollars from Claude Code's transcripts, main and subagents,
first main call left out; its pair differences agree with Claude Code's own `total_cost_usd` to a few cents. On the
eight fix tasks of section 29: P $1.91, R $2.29 (+20%), R higher in all 8 pairs. Tokens halved (6.0M to 3.1M) but
what went away was cheap cache reads, and the Opus subagents' writes and output cost more than that. So the claim of
sections 29 to 31 and of D-0028, that the hand-off costs less, holds for tokens, not for money.

Arm Q: R's hook asking for the subagent on Haiku 5.5 (the Agent tool's `model: "haiku"`, set by the
prototype hook), same eight tasks. All 8 succeeded; P $1.91, Q $1.04 (-45%), Q lower in 7 of 8,
median 0.47. The subagents cost under a cent a run; what is left is the main session. The one dearer pair (h30 x05,
1.17) is the main model checking Haiku's fix, finding it incomplete and fixing it itself (7 main calls): the check
is what kept the success. Time: P 790 s, R 1,318 s, Q 1,222 s.

## 33. The measure fixed, and every session experiment judged again in dollars

Two more faults in the measure of sections 18 to 32, found by checking the run records against Claude Code's
transcripts: the records undercount the main session's output too (about 2,000 tokens a run in the transcripts,
12 to 750 in the records), as `G5P.claude_calls` took usage from the stream, where a call's output is a snapshot;
and they miss some subagent calls entirely (93 recorded, 109 in the transcripts). Calls, inputs, cache reads and
cache writes were right. With output at five times input, about a fifth of each run's dollars was missing.

Fixed: `G5P.claude_calls` takes each call's final message from the session's transcripts (`G5P.final_usage`,
`G5P.session_transcripts`), with the whole output, the cache writes by lifetime and the model, in all five runners;
`G5P.usd` prices a call. `experiments/transcripts/rejudge.rb OUT A B` judges any results file in dollars: it finds each
run's own calls in the transcripts by their inputs, writes and reads, takes all its session's subagent messages, and
leaves the first main call out. On the hand-off it gives what `true_cost.rb` gives from the copies' directories
(P $1.91, R $2.29). `experiments/sessions/judge.rb` is superseded. Every session run was found again:

| Results | Arms | Earlier verdict | In dollars |
|---|---|---|---|
| forks | P, K (batch) | noise | K lower in 12 of 18, median 0.97, -3% to -9% |
| discovery | P, K | -1% | K lower in 10 of 15, median 0.95 |
| deleg | P, D (delegate) | D fails, median 1.09 | D lower in 0 of 18, median 1.99 |
| review | P, H (stash hook) | H fails, median 1.04 | H lower in 5 of 18, median 1.07 |
| stash | P, H | no firing | H lower in 7 of 12, median 0.98 |
| tests | P, H (never fired) | noise | H lower in 5 of 18, median 1.11 |
| work | P, W (gather in one agent) | W -24% to -32%, 11 of 12 | W lower in 5 of 12, median 1.11 |
| workR | P, R (hand-off) | R -17%, -7% | R lower in 0 of 8, median 1.22 |
| note | P, R | R -23%, -12% | R lower in 2 of 8, median 1.10 |
| workQ | P, Q (Haiku hand-off) | - | Q lower in 7 of 8, median 0.46, -54% and -37% |

`tests` is the noise floor: H never changed anything there, and still its median is 1.11 with 5 of 18 lower; a
median within about ten percent of 1 shows nothing. On that floor, W's and R's savings were the measure's: they
cut cheap cache reads and added output. Only Q, the subagent on Haiku, saves money beyond noise. The chains results
(`experiments/chains/results`) cannot be judged again: their temporary projects and transcripts are gone; they were
judged in weights with most output missing.

## 34. What a restricted box can use to hold context (checked in the guest)

Before designing a Ruby session that holds the context, each mechanism was tried through `rax ruby` in a scratch
project (patched CRuby 4.0.10, restricted box):

- Works: values kept between calls (an index of 41 files built in one call, queried in the next in 0.04 ms); Prism;
  `TracePoint` on the project's code, `:line` (which lines ran: per-line coverage without Coverage) and `:call` and
  `:return` with return values; `Ractor` (parallel parsing of shareable strings), `Fiber`, `Thread`; `GC.stat`,
  `GC.start`, `ObjectSpace::WeakKeyMap`, finalizers. TracePoint and WeakKeyMap objects are not kept across a restart
  of the session; the data collected with them is.
- Refused by the box, by design: `coverage.so` and `objspace.so` (not on the extension allowlist of box.c: Coverage
  is one table for the whole process, ObjectSpace reaches other boxes' objects) and `ObjectSpace.each_object`.
- Refused, and in the way: minitest, because it loads `etc.so`, which reads the user database outside the project.
  So the project's tests cannot run in the box, and the box starts no process to run them elsewhere.
- Refused: the agent's transcript (`~/.claude`), outside the project. Only the host, which is trusted, or the
  model's own `rax ruby` calls can bring the conversation into the session.

## 35. Tests run in the box (CRuby rax-box 13b198a)

Every refusal in section 34 came from the patched CRuby itself (box.c's allowlist, its path gate, its process and
`srand` gates), none from an agent hook or the agent's sandbox. Two were in the way of running tests, and both are
now made to work in Ruby rather than around it:

- `etc` is on the allowlist. In a restricted box the functions that tell of users, groups and the host (`getlogin`,
  `getpw*`, `passwd`, `getgr*`, `group`, the `*ent` functions, `Passwd.each`, `Group.each`, `uname`) raise
  SecurityError, as socket's do. `nprocessors`, `sysconf`, `confstr` and `IO#pathconf` stay open, and so do
  `systmpdir` and `sysconfdir`, which only name a path the path gate still guards.
- A restricted box running in a ractor it did not make has its own default random generator, kept in its
  ractor-local table as `Ractor[]` already is. `srand` is no longer refused; it seeds only the box's sequence, and
  `rand` in a box no longer reads or moves the host's.

Checked through `rax ruby` in a scratch project: minitest loads and runs the project's tests in one call (7.5 ms), a
`TracePoint(:line)` around the run records which lines of `lib/` ran, and the result and the lines are still there on
the next call. Files loaded with `require_relative` are traced by their absolute path.
