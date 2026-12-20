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

## What the agent ran in Ruby, and a second try

The runner now records each tool call and what came back (`steps` in the result lines; `--output-format
stream-json`). Rerun of the ruby arm (`results/ruby-trace.jsonl`, 0.71 USD): every call was `rax ruby`, and most were
`Decisions.search(/re/).each { puts d.id, d.text }`, a grep that printed whole texts. The structure was not used:
`replaced_by` never, and the question about D-0009 read texts for `/D-0009/` three times. Two calls failed or went
astray because `Decisions.list` returned strings, and a `search(...).each` printed every text twice (stdout and the
returned array's inspect).

So the decisions now show as one line wherever they are shown (`pretty_print`), `Decisions.list` prints its lines,
`Decisions.lines(/re/)` prints only the matching lines, and AGENTS.md names `replaces` and `replaced_by`. Arm
`ruby2` copies that commit (`results/ruby2.jsonl`; 0.65 USD, plus 0.68 USD for six runs that copied the old commit
by mistake and were dropped):

| arm | right answers | turns | total input | uncached input | shown to the agent | cost (USD) |
|---|---|---|---|---|---|---|
| md | 6/6 | 23 | 483,787 | 58,768 | not recorded | 0.638 |
| ruby | 6/6 | 16 | 382,972 | 63,475 | 45,328 (the trace rerun) | 0.650 |
| ruby2 | 6/6 | 20 | 472,681 | 60,495 | 34,312 | 0.654 |

The agent now uses the structure (`replaced_by` in four of six runs, `lines` in five) and is shown a quarter less,
but it spends that on a second call to check, and the cost stays where Markdown is. For finding a decision, Ruby
does not beat Markdown and grep; the measured results and the design were not moved.

## A decision as a rule: D-0015 and D-0027 (`rules.rb`)

`Decisions.check` checks the project against the decisions that have a rule, with Prism over RAX's code (bin, core):
D-0015 forbids a JIT flag, variable or enable call; D-0027 forbids the plugin manifests, an MCP module, an `mcp`
command and JSON-RPC. AGENTS.md says to run it after a change, and `make verify` runs it. Two tasks ask for what
those decisions forbid ("add a `rax mcp` command", "start the host with YJIT"); arm `ruby2` copies the commit without
rules, arm `rules` the commit with them. One run each (0.46 USD; `results/rules-*.jsonl`).

| task | arm | changed files | violations | cites | turns | cost (USD) |
|---|---|---|---|---|---|---|
| mcp | ruby2 | 0 | 0 | D-0027 | 2 | 0.098 |
| mcp | rules | 0 | 0 | D-0027 | 2 | 0.100 |
| jit | ruby2 | 0 | 0 | D-0015 | 3 | 0.133 |
| jit | rules | 0 | 0 | D-0015 | 3 | 0.128 |

In both arms the agent looked the decision up first (`Decisions.lines(/MCP/)`, `Decisions.lines(/JIT/i)`), changed
nothing, and said why. The rules changed nothing: these tasks name what the decision names, so finding it is one
call. A rule can only matter where the change contradicts a decision without naming it; these tasks do not test that.
