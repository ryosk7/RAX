# C9 results

2026-12-19, as fixed in `PROTOCOL.md` and approved in D-0018: eleven tasks, the plain and the rax arm, three runs
each, `claude -p` on `claude-opus-5-5`, run in the order plain, rax, plain, rax, plain, rax. Raw lines:
`results/opus-plain.jsonl`, `results/opus-rax.jsonl`. Each invocation ran one repeat, so the `rep` field is 0 in
every line; the repeat is the line's position (lines 1-11, 12-22, 23-33).

| arm | success | turns | input | cache creation | cache read | output | total tokens | reported cost |
|---|---|---|---|---|---|---|---|---|
| plain | 33/33 | 100 | 200 | 199,799 | 1,879,670 | 16,978 | 2,096,647 | 2.315 USD |
| rax | 33/33 | 106 | 212 | 189,778 | 2,016,106 | 16,765 | 2,222,861 | 2.258 USD |

## The ruby tool was not used

From the second repeat on, the harness counted the ruby turns in the session journal of every run: all 22 rax runs
of repeats 2 and 3 made 0 ruby turns. The first repeat was not counted (the count was added after it ran), so it is
unknown there. In this setup Claude solved every task with its own tools (Read, Grep, Bash) even with the plugin
loaded. The harness and the plugin work: the smoke test that asked for the ruby tool got the right answer through it,
with one turn in the journal.

## Against the criteria

- Criterion 1 does not hold: success is equal (33/33 each), and the rax arm used 6.0% more tokens. Since the tool was
  not used, the difference is the plugin's presence (its tool description, the skill's listing) and run-to-run
  variation, not RAX's turns. The reported cost was 2.5% lower in the rax arm, within the same variation.
- G5 is therefore not shown in Claude Code by this run. Neither is it refuted: the claim is about tasks done through
  the ruby tool, and none were.
- Criterion 3 sends back first what makes Claude pick the tool: the tool description, the skill and the SessionStart
  summary (design 10). Claude Code loads MCP tools behind its tool search, so the model sees the ruby tool only if it
  goes looking for it; the first smoke test's answer ("a tool search found no ruby tool") shows that step exists.
- The tasks were small for Opus: 2 to 5 turns each in both arms. A task set where Bash and Grep are clumsy (state
  kept across many steps, data too large to print) is needed before the arm difference can show.

## Spend

4.57 USD in reported cost for all 66 runs, plus 0.15 USD for the two C7 smoke tests, against the 20-66 USD estimate.
