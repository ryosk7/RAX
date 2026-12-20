# RAX memory: the session in place of the context (proposal)

Status: steps 1 to 4 of section 9 built (2026-12-20); the quality test (step 5) not run. It changes what RAX is for: from a Ruby the agent calls, to the agent's working
memory, so that the context each model call carries stays small. Nothing here is built until the person agrees, and
the quality test (section 8) decides whether it stays. Evidence: `docs/research/where-tokens-go.md`.

## 1. Why

- In 1,446 Claude Code transcripts on one machine, 78.7% of input tokens are in calls after the 25th of a
  transcript, where a call carries 116,000 to 225,000 tokens on average against 44,500 in the first 25. The cost is
  the size of the context each call carries again.
- Every design that shortened what enters the context (decisions as Ruby, rules, `Code`, skipping re-reads, not
  resending commands, targeted reads) saved under 1% of input when replayed on those transcripts. RAX's session held
  a copy of what the context held, never a replacement: the harness keeps every result in the context.
- Replayed with the context dropped once it passes 100,000 tokens (the smallest auto-compaction window Claude Code
  allows), the compaction call included, and work going on from the first call's size plus a handover of 5,000 to
  20,000 tokens, input falls by 56% to 60% (63% to 69% in this repository's sessions).
- Quality decides whether that is real. Summaries written by an LLM lose what the work needs: a context rewritten in
  full collapsed from 18,282 tokens to 122 and its accuracy fell below no adaptation (ACE, arXiv:2510.04618); a
  coding agent loses its direction after a summary compaction (arXiv:2611.38421); LLM summaries do no better than
  hiding old observations (arXiv:2508.21433). Replacing the context instead holds or raises quality: the input kept
  as a REPL variable that the model reads with code (Recursive Language Models, arXiv:2512.24601), a small state
  updated each turn in place of the history (MEM1, arXiv:2506.15841), sub-work folded into its result
  (arXiv:2510.11967). Long contexts themselves lower accuracy (Chroma, Context Rot, 2025).

So the memory must come from the work itself, mechanically, not from a summary; and the context must be something
that can be dropped at any time without losing anything.

## 2. The design in one paragraph

Claude Code works as it does today: its prompt, tools, loop and compaction are untouched. RAX records every step of
the work as data in the project's host: each tool call with its input and output, each prompt of the person, each
`rax ruby` call (already journaled), each file the work changed. When the context is compacted, Claude Code's
summary is asked to stay short, and the new context receives an index computed by RAX from that record: what the
person asked, in their words; what the work decided and changed; what is recorded and how to get it. The details
stay in the session, as Ruby values the model reads with code when it needs them. A smaller auto-compaction window
makes the context drop early and often; the record makes dropping it lose nothing.

## 3. What is recorded, and how

All through Claude Code's documented hooks (code.claude.com/docs/en/hooks), installed by `rax setup claude`:

| hook | recorded |
|---|---|
| UserPromptSubmit | the person's prompt, verbatim |
| PostToolUse (every tool) | `tool_name`, `tool_input`, `tool_response`, `tool_use_id`, time |
| PostToolUseFailure | the same, with the error |
| PreCompact, PostCompact | that a compaction happened, its trigger, and the summary it produced |

- Each hook runs `rax record <event>` with the hook's JSON on stdin. The host stores it as data in the project's
  store (outside the project, under the RAX home): one JSON line per step in `work.jsonl`, outputs over 4 KB as
  blobs, written atomically like the journal. The host never evaluates it (AGENTS.md).
- `rax ruby` turns are already in the journal with their code, output and writes; the record links to them.
- Nothing is recorded unless `rax setup claude` was run for the project; `rax work off` stops recording.

## 4. The work in the guest: `Work`

The guest gets read access to the record as plain data, the same way it gets the journal now (B3: copies of plain
data cross, never objects):

- `Work.steps` (Data values: `id`, `at`, `tool`, `target`, `bytes`, `summary` of one line), `Work[id].input`,
  `Work[id].output` (a String, from the blob when large), `Work.find(/re/)` over inputs and outputs,
  `Work.prompts`, `Work.files` (paths changed, with the step that changed each), `Work.compactions`.
- Explicit state the agent may set, kept with the record: `Work.goal = "..."`, `Work.decide "..."`, `Work.todo`,
  and the existing `keep "note"`. These are optional; the index works from the record alone.
- Large data the model would otherwise read into the context can be read in Ruby from `Work[id].output` or from the
  files directly, and only the needed part printed (the RLM pattern).

## 5. The index a new context receives

Computed by the host from the record, never written by a model, capped at 5,000 tokens (H in section 1):

1. The person's prompts since the work began, verbatim, newest last; older ones cut to their first lines when the cap
   is near, with the step id to read them whole.
2. `Work.goal`, the decisions (`Work.decide`, `keep`), the open todos.
3. The files changed, with the size of each change (from the journal and the record, checked against `git diff
   --stat`).
4. The last 20 steps, one line each: id, tool, target, result size.
5. The session's values: top-level names with class and size (as the image already lists them).
6. One line on how to read more: `rax ruby -e 'puts Work[42].output'`, `Work.find(/re/)`.

It is given by the SessionStart hook for `compact`, `clear` and `resume` as `additionalContext`. For `startup` the
index of the previous work is offered only when the person's first prompt continues it (not decided here; first
version: `compact`, `clear` and `resume` only).

## 6. When the context drops

- Hooks cannot clear or compact the context; only the person and Claude Code's auto-compaction can. The lever is the
  auto-compaction window (`autoCompactWindow`, at least 100,000 tokens). It is the person's setting: `rax setup
  claude` proposes 100,000 and writes it only when asked.
- PreCompact gives Claude Code's summary its instructions (stdout, up to 10,000 characters): keep it to what is in
  progress and what is uncertain, and leave out file contents, tool outputs, decisions and prompts, which RAX keeps
  and gives back in the index. The summary cannot be replaced by a hook, so it stays Claude Code's.
- The person's `/clear` gets the index too, so clearing between steps of one piece of work loses nothing.

## 7. What does not change, and what is open

- Claude Code's tools, prompt and loop stay as they are; no tool is removed, no output is changed. PostToolUse can
  replace a tool's output with a shorter one (`updatedToolOutput`); this design does not use it, since it changes
  what the model sees of its own tools. It is a later option for the person to decide, measured separately.
- The containment boundary is unchanged: the hooks run in Claude Code's trusted process, the host stores data, the
  guest reads copies.
- Open, for the person: the record holds whatever Claude Code's tools returned, including outputs from outside the
  project (a Read of a file elsewhere, a command's output). The guest reading it gives guest code data from outside
  the project, data the model already saw. Either the guest gets all of it, or only steps whose paths are inside
  the project and the person's prompts. First version: only those.
- Open: whether a smaller window costs more in dollars than in tokens, since each compaction writes a new cache
  prefix (arXiv:2607.12161 found token cuts that raised the bill). The test records both.

## 8. The quality test

The claim: with RAX memory and a 100,000-token window, long work succeeds at least as often as with Claude Code's
defaults, with fewer input tokens. Three arms separate RAX's part from the window's:

| arm | window | RAX memory |
|---|---|---|
| A | Claude Code's default | no |
| B | 100,000 | no (Claude Code's own compaction only) |
| C | 100,000 | yes |

- Tasks: long work with an oracle, taken from this repository's history: check out the parent of a commit that
  added code and tests, give the commit message as the task, success is the commit's tests and `make verify`
  passing. Three such commits, each large enough to need more than 100,000 tokens of context. Chosen and committed
  with their oracles before any run.
- Measures, fixed before the runs: success first; then input tokens, calls, compactions, and cost.
- Runs: 3 tasks x 3 arms, once each first (9 runs). Long Opus runs cost roughly 1 to 4 USD each, so 10 to 35 USD;
  the exact plan and cost are shown to the person before running, and more runs only where the first ones leave the
  answer open.
- C must match A on success to stay. If B matches A as well, the window alone does the work and RAX memory is not
  needed for it.

Before the paid runs, two free checks on the transcripts: the index's real size (built from recorded sessions, it
must stay under the cap), and the replay of section 1 with that size.

## 9. Order of work

1. `rax record` and the hooks; `work.jsonl` and blobs in the store; tests with recorded hook JSON. No model calls.
2. `Work` in the guest (read only, plain data); tests.
3. The index, SessionStart and PreCompact; `rax setup claude` writes the hooks and proposes the window; tests.
4. The two free checks of section 8.
5. The quality test, after the person agrees to its plan and cost.

### Built (steps 1 to 4)

- `rax record` (UserPromptSubmit, PostToolUse, PostToolUseFailure, PostCompact) and `rax hook pre-compact`
  (`core/lib/rax/work.rb`, `hook.rb`): `work.jsonl` and blobs in the project's store, one locked append per step,
  about 0.16 s a hook. `rax work [list|show ID|find RE|off|on]` reads the record from the agent's shell without a
  host or a guest (`work_cli.rb`); `rax setup claude` allows it, installs the hooks and proposes the window,
  `--window N` writes it.
- `Work` in the guest (`core/guest/driver.rb`): the host sends the steps the guest has not seen with each turn; a
  new guest gets them all again. Only the person's prompts and calls of Read, Write, Edit, MultiEdit, NotebookEdit,
  Grep, Glob and LS whose path resolves inside the project (links followed) cross; shell commands and the web do not.
  `Work.goal`, `Work.decide` and `Work.todo` are not built: `keep` covers notes, and the index works without them.
- The index (`work_index.rb`), capped at 17,500 bytes, given by SessionStart for `compact`, `clear` and `resume`.
- Claude Code only: Codex's hooks are not wired yet.
- The free checks (`experiments/transcripts/index_size.rb`), every transcript fed through the record and indexed at
  each point a 100,000-token window would compact: 210 compactions; the index takes 1,404 tokens at the median,
  2,385 at the 90th percentile and at most 5,823 (the cap). Replayed with the index plus 2,000 tokens for Claude
  Code's summary as the handover: input -60.4% (this repository: -69.3%, median 1,613). The record of all
  1,450 transcripts takes 121 MB.

This replaces the handle idea of `rax-runtime.md` section 2 (outputs kept as objects) with the record, which keeps
every output without changing any tool. `Code`, the decisions in Ruby and the rules are left as they are until this
is decided.
