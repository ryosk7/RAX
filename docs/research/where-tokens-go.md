# Where the tokens of Claude Code sessions go

Before building or measuring more, we looked at where input tokens are spent in real work, from the Claude Code
transcripts on one development machine. Nothing was sent anywhere and no model was called. The scripts are in
`experiments/transcripts/`; only aggregate figures are kept here. The goal stays fewer tokens, without taking
anything away from Claude Code or another CLI: their own prompt, tools and loop are left as they are.

Data: 1,446 transcripts (main sessions and subagents, many projects), 21,995 model calls and 2.55 billion input tokens
(new, cache-write and cache-read together). The numbers for this repository's sessions alone (100 transcripts, 4,459
calls, 0.80 billion tokens) are given in brackets where they differ. Tool results are estimated at 3.5 bytes a
token. A result counts once for every later call in the same context, until a compaction.

## Long sessions spend most of it

| call in the transcript | average input tokens per call |
|---|---|
| 1-25 | 44,523 |
| 26-50 | 116,166 |
| 76-100 | 205,612 |
| 200 and later | 225,161 |

78.7% of all input tokens are in calls after the 25th of a transcript. Every G5' task, and every comparison in
`experiments/kb/` and `experiments/g5p/` so far, took two to five calls: they measured the other 21%.

## What the input is made of

| part | share of all input |
|---|---|
| each context's first call, repeated (system prompt, tools, instructions; an upper bound) | 41.9% (38.5%) |
| results of reading and searching (Read, cat, sed -n, grep, find, ls) | about 15% (11.5%) |
| the model's own Bash commands, Ruby given to `rax ruby` included | 6.6% (6.5%) |
| the person's messages and injected reminders | 6.0% (3.5%) |
| the model's text and the content it gave Write | 4.1% |
| `rax ruby` results | 0.9% (3.0%) |

## What three designs would save, replayed

`savings.rb` replays the transcripts against three designs that leave Claude Code as it is:

| design | saved, share of all input |
|---|---|
| a Read of the same file and range again in a context returns only what changed | 0.00% |
| lines of a command already sent earlier in the context are not sent again (a helper defined once) | 0.55% |
| a whole-file Read that leads to an edit returns only the method around the edit, or 60 lines (optimistic) | 0.24% |

None of them is worth building for tokens. A second Read of the same range never happened; 19% of Read calls open a
file read before, but at another range, paging through it.

## Calls that only look

`calls.rb` counts the calls whose every tool use only looks (Read, Grep, Glob, or a Bash command that reads, searches
or lists and writes nothing):

| | share of all input |
|---|---|
| calls that only look | 26.0% (25.4%) |
| such calls after the first in a row of them | 12.7% (11.5%) |

Rows of look-only calls: 1,586 of one call, 695 of two, 412 of three, 229 of four, 199 of five, 324 of six or more.

A call costs its whole context, about 44,000 tokens early in a session and over 200,000 late. One call fewer saves
more than every content-level design above together. So the place where RAX can cut tokens without touching the CLI
is the number of calls the model makes to look, in long sessions: a row of looks that one call could have answered.
12.7% is an upper bound, since a later look often depends on what the earlier one found.

## What follows

- Compare designs by the calls they save in long sessions, not by the bytes they shorten, and not on short fresh
  tasks.
- Before any paid run, estimate a design's effect by replay as above; run paid tests only to confirm an effect
  larger than their noise.

## Dropping the context and going on from a handover

The cost per call grows with the context: the harness keeps every result in it, so state kept in RAX's session was a
copy of what the context held, never a replacement. `handover.rb` replays the transcripts as if the context were
dropped every N calls and the work went on from a handover of H tokens; a restart pays the first call's size again,
plus, in the stricter rows, one call at the full size to write the handover and two calls to look again:

| N | H | write + look again | all transcripts | this repository |
|---|---|---|---|---|
| 25 | 5,000 | no | -58.0% | -61.3% |
| 25 | 10,000 | no | -56.1% | -59.2% |
| 25 | 10,000 | yes | -51.2% | -53.6% |
| 25 | 20,000 | yes | -47.0% | -49.1% |
| 50 | 10,000 | yes | -44.7% | -45.5% |
| 15 | 10,000 | yes | -51.7% | -54.6% |

About half the input tokens, against at most 13% for any design above. The figure assumes the handover loses nothing
the later work needs: that is the open question. Restarting alone is something the CLI can already do (a clear, a
compaction, a new session); what decides the gain is whether the work goes on as well as without the restart. Its
cost side is fixed above; its quality side needs a test on long work.

## Programs instead of calls, data instead of context

Two lines of work cut agent tokens by more than shortening anything: keeping the data in a REPL variable that the
model handles with code and never reads whole (Recursive Language Models, arXiv:2512.24601; programmatic tool
calling), and turning a solved run into a program that later runs with few or no model calls (Agentic Plan Caching,
arXiv:2506.14852; AgentRR, arXiv:2505.17716; programmatic skills, arXiv:2504.06821 and 2608.11338). `reuse.rb` bounds
both on these transcripts (this repository in brackets):

| bound | share of all input |
|---|---|
| calls that only repeat an earlier call of the project, exactly | 4.7% (1.1%) |
| the same, by shape (paths, numbers and quoted text abstracted) | 15.6% (12.9%) |
| the same, by a shape seen three times or more | 9.4% (7.6%) |
| tool-result lines re-read until a compaction | 17.6% (17.1%) |
| of those, lines nothing later mentions (no path or identifier from them) | 6.8% (6.0%) |

Both are upper bounds: a repeated command still needs its result judged, and a line not quoted later may still have
been read to decide. Coding work here repeats less than the web and game tasks those papers measure. The largest
figure stays the size of the context each call carries (about half, above), which is also what Recursive Language
Models set against compaction: the data and the state live in the REPL and the context stays small.

Claude Code cannot be told to clear its context by a hook; what drops it is auto-compaction, whose window is at least
100,000 tokens. Replayed with that threshold (`replay_window` in `handover.rb`; the compaction call counted at the
size it reads):

| window | H | all transcripts | this repository |
|---|---|---|---|
| 100,000 | 5,000 | -60.2% | -68.8% |
| 100,000 | 10,000 | -58.5% | -67.1% |
| 100,000 | 20,000 | -55.8% | -63.0% |
| 150,000 | 10,000 | -55.5% | -64.2% |

`docs/design/rax-memory.md` turns this into a design and a test of its quality.

## The bound of keeping the material out of the context (2026-12-21)

`experiments/transcripts/material.rb` weights every token by its price (cache write 1.25, cache read 0.1, output 5,
relative to new input) and follows each tool result from the call that writes it to the cache to every later call
that reads it again. All 1,451 transcripts (this repository's 101 in brackets where they differ):

| part of the cost | share |
|---|---|
| output (the model's text, thinking and the code it writes) | 22.5% (20.2%) |
| the first call's context (system prompt, tools, CLAUDE.md), read again by every call | 14.5% (14.1%) |
| tool results, written once and read again | 14.4% |
| of which tests and searches | 3.4% (3.8%) |
| of which files read, read again after their first call | 4.4% (5.0%) |
| the rest: the model's own messages and thinking kept in the context, prompts, reminders | about 49% |

The transcripts show only 56% of the context's growth as text; most of the rest is thinking kept in the context
(3,141 of 3,424 thinking blocks are stored without their text) and attachments. So a design where tests and searches
are answered in Ruby and files are read once outside the context bounds at 7.8% (8.8%) of the cost, before the cost
of its answers and of reading outside, and all tool results together at 14.4%. The context is mostly the model's own
work and Claude Code's fixed prompt, which RAX cannot take away without taking away what the CLI does.

## Where the output goes (2026-12-21)

Output is priced at five times new input and the thinking in it stays in the context, so it is most of what is left.
`output.rb` gives each call's output tokens (the last usage of its message) to what the call answered and what it did.
All transcripts (20.0 million output tokens):

- What the call answered: a file read 26.9%, a search 25.2%, an edit's result 16.3%, the person's prompt 9.0%,
  another command 8.9%, a test 3.9%; any failed result 6.4%.
- What it did: an edit 26.5% (38.7% in this repository), a search 13.6%, a read 9.6%, a test 7.1%, a reply 6.4%,
  other tools (web, plans, MCP) 27.1%.

So half of the output, thinking included, follows reading and searching: the model working out what it saw.
`written.rb` checks whether what it then writes could be produced mechanically: of 68,118 lines written with Write
and Edit, 12% (6% of bytes) were already in what the session had read or in the text replaced; in this repository 9%
(4%). What agents write is new text, not copies a program could make.
