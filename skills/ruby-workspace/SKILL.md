---
name: ruby-workspace
description: How to use the ruby tool's persistent per-project Ruby session as a workspace. Use when a task reads or aggregates many files or large outputs, needs intermediate results or notes kept across steps or sessions, or repeats a computation that a small helper method could do.
---

# The project's Ruby session

The `ruby` tool runs your code in a CRuby 4.0.10 session that belongs to this project. Locals, methods,
classes and constants stay for later calls, and for later Claude Code sessions in the same project. At the start
of a session you are told what it already holds.

## When it pays off

- **Many files or large outputs.** Read and aggregate them in Ruby and bring back only the summary: counts,
  the few matching lines, a small table. The data stays in the session for the next question.
- **Working notes.** Keep plans, findings, checklists and intermediate results as Ruby values instead of
  Markdown notes: `Finding = Data.define(:file, :line, :note)`, `findings = []`, `todo = %w[...]`. They are
  there in the next call and the next session.
- **Repeated work.** Define a helper once (`def todos_in(path) = ...`) and reuse it across turns and sessions.

## How

- The working directory is the project: read and edit it with `File`, `Dir`, `IO`, `CSV`, `JSON`, and `Prism`
  for Ruby code. `.git/` is read-only. Each call's result lists the files it wrote with line counts; `ruby_undo`
  puts the latest call's writes back.
- Keep knowledge worth reusing as Ruby in `.rax/<topic>.rb` (methods, classes, constants, data): every `.rb`
  file there is loaded when a session starts, and the person can read, edit and commit it.
- There is no network and no subprocess (`system`, backticks and `spawn` fail).
- End a call with the value you want to see; it comes back as `inspect`, cut at 2,000 characters. Ask for a
  summary (`.size`, `.first(5)`, `.tally`), not the whole value.
- Keep values dumpable so they survive a restart: no default-proc hashes for state worth keeping
  (`Hash.new(0)` is fine, `Hash.new { ... }` is not), no procs, IO or threads in session values. The tool
  says which values will not be kept.
- A turn that raises keeps what it did before the error. A turn that is killed (time, memory) loses its
  changes, and the session is restored to the end of the previous turn.
- `keep "note"` keeps a short note (a decision, where something is) that the next session and a compacted
  context are told; `keep` lists the notes, `keep "note", drop: true` removes one.
- `ruby_reset` discards the session (it is archived) when you want a clean start.
