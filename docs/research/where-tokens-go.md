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
