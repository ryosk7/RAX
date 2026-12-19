# What Ruby's runtime can give the LLM (proposal)

Status: proposal, not approved. It lists parts of CRuby that RAX does not use yet and that could make the LLM's
work better, each tied to published work and to a measurement. Nothing here changes rax-next.md until the person
agrees. The boundary (rax-next.md 5) comes first: every item runs inside a restricted box, with the B2 rules for
TracePoint, Fiber and Ractor.

## 1. The premise, measured elsewhere

- LLMs act better by writing code than by calling tools one at a time: CodeAct reports up to 20% higher success
  over JSON or text actions across 17 models (Wang et al., ICML 2024). Cloudflare's Code Mode turns MCP tools into
  an API the model writes code against, and reports a 99.9% cut in input tokens for a large API.
- RAX is that pattern with a real CRuby. The items below are what a language runtime adds beyond "run the code".

## 2. Context as objects, not tokens (RLM)

- Recursive Language Models keep a long input in a REPL variable; the model writes code to slice it and calls
  itself on the pieces, instead of reading it into its context (Zhang, Kraska and Khattab, 2025).
- In RAX: file contents, command output and search results stay Ruby objects in the box. The reply to the model is
  a short `inspect` plus a handle; the model's next code works on the handle. A host grant `llm(prompt, input)`
  (a B3 grant, a C object) lets box code ask the model about a piece.
- Measure: tokens per task and success in G5' with and without handles.

## 3. Runtime evidence on demand (TracePoint)

- LDB splits a failing program into basic blocks and shows the model the variable values after each block; it
  reports up to 9.8% over baselines on HumanEval, MBPP and TransCoder (Zhong, Wang and Shang, ACL Findings 2024).
- The evidence is mixed: SemCoder and the Self-Debugging authors report that raw traces can hurt, and a 2026 study
  finds traces help in only two of six prompt settings. So traces are opt-in, small and targeted, never a dump.
- In RAX: after a failed call, the model may ask for `trace(:method_name)`. The box reruns that call under a
  TracePoint scoped to its own frames (B2) and returns the locals at each `:line` group or each return, capped.
  `RubyVM::InstructionSequence#to_a` gives the block boundaries LDB uses.
- Measure: repair rate per failed call with and without `trace`, on the G5' tasks.

## 4. Coverage as the steering signal (Coverage)

- CoverUp runs the LLM's tests, measures line and branch coverage, and tells the model which lines are still
  uncovered; it reports 80% median coverage against 47% for CodaMosa (Altmayer Pizzorno and Berger, 2024).
- In RAX: `Coverage` (oneshot lines, branches) runs inside the box around the project's tests; the reply names the
  uncovered lines of the methods the model just changed.
- Measure: coverage and accepted tests per task.

## 5. Branches the model can try and throw away (Box, later B7 and B8)

- Tree search over actions helps when each step can be undone: LATS reports 94.4% pass@1 on HumanEval with GPT-4
  (Zhou et al., ICLR 2024). Agent sandboxes now add millisecond checkpoint and rollback for this (DeltaBox, 2026),
  or fork primitives (Kaffes et al., 2025).
- In RAX: a child box per candidate. Definitions are already separate per box; values need the box image (B7) and
  the write-barrier change list (B8), which give a delta checkpoint inside one process. Candidates run the same
  tests; one is kept, the others dropped with their box.
- Measure: success and tokens with N candidates against one.

## 6. Code that pauses for the model (Fiber)

- Code mode stops at the end of each call, so a program that needs a judgement halfway has to be split by the model.
- In RAX: box code calls `ask(question, data)`; the box's fiber yields to the host, the host returns the question to
  the model as the call's result, and the next call resumes the same fiber with the answer. The program keeps its
  stack and locals across turns. Fiber storage is the box's own (B2).
- Measure: turns and tokens on tasks that need a mid-program decision.

## 7. Parallel checks without shared state (Ractor)

- Independent checks (test shards, property checks over generated inputs) can run in ractors made in the box; B2
  keeps each ractor restricted and gives the box its own ractor-local storage. `Ractor.make_shareable` hands every
  ractor the same frozen snapshot.
- Measure: wall time per task; no change in results.

## 8. Errors the model can act on (Prism, error_highlight, did_you_mean)

- Type errors are most compile errors of LLM code in typed languages (94% in Mündler et al., PLDI 2025). Ruby has no
  compile step, so the parser and the error message are where the model learns it was wrong.
- In RAX: Prism parses the code before the box runs it (5.3) and returns every syntax error with its location at
  once; runtime errors carry error_highlight's column and did_you_mean's suggestion.
- Measure: retries per error class.

## Sources

- [Executable Code Actions Elicit Better LLM Agents (CodeAct)](https://arxiv.org/abs/2402.01030)
- [Code Mode: the better way to use MCP](https://blog.cloudflare.com/code-mode/) and [Code Mode: give agents an entire API in 1,000 tokens](https://blog.cloudflare.com/code-mode-mcp/)
- [Recursive Language Models](https://arxiv.org/abs/2512.24601)
- [Debug like a Human: LDB](https://arxiv.org/abs/2402.16906)
- [SemCoder](https://arxiv.org/pdf/2406.01006), [Do Code Semantics Help?](https://arxiv.org/pdf/2509.11686), [On the Limits of Execution Traces for Repairing Assertion Failures](https://arxiv.org/pdf/2611.09212)
- [CoverUp: Coverage-Guided LLM-Based Test Generation](https://arxiv.org/abs/2403.16218)
- [Language Agent Tree Search (LATS)](https://arxiv.org/abs/2310.04406)
- [DeltaBox](https://arxiv.org/abs/2605.22781), [Kaffes et al., fork for agentic exploration](https://arxiv.org/pdf/2510.05556v1)
- [Type-Constrained Code Generation with Language Models](https://arxiv.org/abs/2504.09246)
