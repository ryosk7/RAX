# Decisions as Ruby or as Markdown: what an agent spends to find one

`run.rb` asks Claude Code (Opus 5.5) six questions about the decisions, each in a fresh copy of this repository:
arm `md` at the commit before the decisions moved (`docs/decisions/*.md`), arm `ruby` at the commit that moved them
into `.rax/decisions.rb`. Nothing else differs; both arms have `rax ruby` set up. One run per question and arm
(12 runs, 1.29 USD); raw lines in `results/`.

| arm | right answers | turns | total input | uncached input | output | cost (USD) |
|---|---|---|---|---|---|---|
| md | 6/6 | 23 | 483,787 | 58,768 | 4,138 | 0.638 |
| ruby | 6/6 | 16 | 382,972 | 63,475 | 3,933 | 0.650 |

By question, total input (md, ruby): entry 67,957 / 48,259; keys 66,838 / 74,524; jit 69,213 / 70,798;
knowledge 115,109 / 46,247; macos 67,462 / 47,257; d0009 97,208 / 95,887.

So: 31% fewer turns and 21% fewer input tokens, all of it cached context read again on each turn; the cost is the
same (+2%), because what `rax ruby` prints is new context where a `grep` printed less. A lookup by id or by one word
(keys, jit) costs the same either way: `grep` finds the file in one step. Where the answer needs the right file
among several (knowledge) or the list (entry, macos), the Ruby arm saves a turn or more. One run each is a trend,
not a result.
