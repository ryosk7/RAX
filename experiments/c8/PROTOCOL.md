# C8 protocol (fixed before the first run)

The loop and model clients this ran were removed with `rax run` (D-0024). To run it again, check out commit
`9a429c8`.

C8 repeats S9 (`experiments/s9/PROTOCOL.md`) with the Ruby running on CRuby 4.0.10 in the contained guest instead
of the subset interpreter: on the same local model and the same tasks, does a task cost fewer tokens through RAX's
own loop than through ordinary JSON tool calling, at no worse success rate? This is the local half of design goal G5.

## Tasks and oracles

S9's `tasks.json` and `checks.rb`, unchanged. A task that no correct run can pass is reported and excluded from both
arms, never edited.

## Setup (both arms)

- Model: the local llama.cpp server's `unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_XL`, temperature 0, thinking disabled
  (`chat_template_kwargs.enable_thinking = false`), at most 1024 output tokens per call, at most 10 model calls per
  task, reached through a loopback forwarder at `C8_BASE_URL` (default `http://127.0.0.1:28181/v1`).
- World: the same files, notes and mail per task, with the same methods in both arms: `files.read(path)`,
  `files.write(path, text)`, `files.list`, `files.delete(path)`, `notes.list`, `notes.add(text)`,
  `mail.send(to, subject, body)`. A missing file raises an error whose message the model sees.
- RAX arm: `Rax::Loop` (`rax run`) over a fresh `Rax::Session` per task (a temporary `$RAX_HOME` and an empty
  project). The world lives in the guest: before the model's first call, one turn that is not the model's defines
  it from the task's data, and after the run another turn writes the final world to `SCRATCH/world.json`, which
  the harness reads for the checks. The system prompt is `Rax::Loop::SYSTEM` plus a short description of the world
  objects. A reply without a ruby block ends the run; its text is the answer.
- JSON arm: S9's baseline unchanged: Chat Completions tool calling with the same methods as tools named
  `tool_method`, plus `finish(answer)`; a reply without a tool call ends the run.

## Metrics per task and arm

Success (every check passes), model calls, input, cached input and output tokens as the server reports them, the
status of every RAX turn, the stop reason, wall seconds.

## Send-back criteria

Applied to the totals over all tasks that are not excluded:

1. The local half of G5 holds if RAX's success count is at least the baseline's and RAX's total tokens
   (input + output) are lower.
2. If RAX succeeds on fewer tasks, the failures are classified (Ruby error the model did not recover from,
   misread observation, wrong use of the world, model error) and the most frequent class decides what changes
   first: the observation format (design 7.4) or the loop's prompt.
3. If RAX succeeds as often but costs more tokens, the observation size (design 7.4) is sent back first.

One run per arm; the numbers are reported as measured, with S9's caveat on determinism (the server batches two
slots).
