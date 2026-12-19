# S9 protocol (fixed before the first run)

The loop and model clients this ran were removed with `rax run` (D-0024). To run it again, check out commit
`9a429c8`.

S9 measures design goal G6 with a local model: on the same model and tools, does a task cost fewer tokens through
RAX's Ruby than through ordinary JSON tool calling, at no worse success rate?

## Tasks and oracles

`tasks.json` was written by an independent agent that was given only a description of the world's tools and the check
vocabulary, and was told not to read this repository. Its checks are the oracle and are not changed after any run. A
task that turns out to be wrong (an oracle that no correct run can pass) is reported as such and excluded from both
arms, never edited.

## Setup (both arms)

- Model: the local llama.cpp server's `unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_XL`, temperature 0, thinking disabled
  (`chat_template_kwargs.enable_thinking = false`), at most 1024 output tokens per call, at most 10 model calls per task.
- The server is reached through a loopback forwarder (`socat` from 127.0.0.1:28181), because RAX's transport refuses
  plain http to other hosts; no credential is sent.
- World: `world.rb`, a fresh in-memory world per task; the same methods in both arms.
- RAX arm: `Rax::Loop` with the journal, the default policy (outward effects ask) and an approver that allows every
  ask. A reply without a ruby block ends the run (the person is absent).
- JSON arm: Chat Completions tool calling with the same methods as tools named `tool_method`, plus `finish(answer)`;
  tool results go back as `tool` messages, errors as `error: message`. A reply without a tool call ends the run.
- Answer: what `finish` was given, else the text of the last reply.

## Metrics per task and arm

Success (every check passes), model calls, input, cached input and output tokens (as the server reports them), the
status of every RAX turn (`unsupported` counts subset violations), outward effects (each would ask under the default
policy), the stop reason, wall seconds, and replay divergences of the RAX session journal (S10 acceptance 2).

## Send-back criteria

Decided now, applied to the totals over all tasks that are not excluded:

1. G6 holds if RAX's success count is at least the baseline's and RAX's total tokens (input + output) are lower.
2. If RAX succeeds on fewer tasks than the baseline, or more than 10% of RAX turns end `unsupported`, the subset or
   the conventions are sent back: the failures are classified (unsupported node or method, wrong use of a capability,
   misunderstood observation, model error) and the most frequent class decides what changes first.
3. If RAX succeeds as often but costs more tokens, the output format (design 6.2) and the observation size (6.4) are
   sent back first.
4. If more than half of RAX's failures are unsupported Ruby that no reasonable subset growth covers, section 12's
   fallback is reopened with the person.
5. Any replay divergence is a bug in RAX and blocks the result until fixed.

One run per arm; with temperature 0 the runs are close to deterministic but not guaranteed to be (the server batches
two slots). The numbers are reported as measured, with that caveat.
