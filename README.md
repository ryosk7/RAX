# RAX

An experimental execution model for LLM agents on CRuby.

RAX gives coding agents (Claude Code, Codex, any agent with a shell) one command, `rax ruby -e '...'`, that runs real
CRuby (ruby master with RAX's patches) in a persistent session per project. Locals, methods, classes and constants survive across calls and
across agent sessions, and every agent working in a project shares its session, so the agent can keep its working
notes and intermediate data as Ruby values and bring back only what it needs. The Ruby runs in a restricted
`Ruby::Box` of a per-project host process, on a CRuby built with RAX's patches (box/): it reads and edits the project
except `.git/`, has no network and starts no process, and every write is journaled so a call's edits can be undone.

Status: the box guest passes its containment and escape suites on Linux (x86_64) and on macOS 15 and 26 (arm64), in
CI with the box Ruby built from the `rax-master` branch of github.com/ryosk7/ruby. There is no
second wall under the box: a memory-safety bug in CRuby becomes an escape into your account. Do not use it on
projects you care about yet.

Design: [docs/design/rax-design.md](docs/design/rax-design.md).

## Install

Requirements: the CRuby that `box/build-ruby` builds from the `rax-master` branch, ruby master with RAX's patches
(installed to `~/dev/cruby/install`, or set `RAX_RUBY` to its `ruby`). `bin/rax` runs it with `RUBY_BOX=1`.

Put `bin/` of a checkout of this repository on PATH and run the setup for your agent:

```
export PATH="/path/to/RAX/bin:$PATH"
rax setup claude   # Claude Code
rax setup codex    # Codex
rax doctor
```

`rax setup claude` allows `rax ruby` and `rax undo` in `~/.claude/settings.json` and excludes them from the Bash
sandbox (the box contains them), adds the SessionStart hook that tells each session what the project's session holds,
and adds a short section on what `rax ruby` is for to `~/.claude/CLAUDE.md`. `rax setup codex` writes
`~/.codex/rules/rax.rules`, which lets `rax ruby` run outside Codex's sandbox, the same hook in `~/.codex/hooks.json`
(Codex asks you once to trust it) and the same section in `~/.codex/AGENTS.md`. Running it again rewrites them in
place and keeps your other settings. To try RAX in one project first, run `rax setup claude --project` in it: the
entries go into that project's `.claude/settings.local.json` (kept out of git) and the section into its `CLAUDE.md`.
With `--handoff` (either form), setup also adds a UserPromptSubmit hook: once a session's context reaches 100k tokens,
it asks Claude Code to do each turn in a subagent, which cost less on long tasks but makes turns slower (D-0028).
A link to `bin/rax` on PATH works too (`ln -s /path/to/RAX/bin/rax ~/.local/bin/rax`). Another agent needs the same three things: `rax ruby` and `rax undo` run without
a prompt and outside its sandbox, `rax hook session-start` at session start, and the section in its instructions.

There is no MCP server (D-0027): with the same tasks, agents spent fewer tokens through `rax ruby` than through an MCP
tool (experiments/g5p/results.md).

## Commands

- `rax doctor`: checks the requirements and runs a contained test turn.
- `rax undo [dir]`: puts back the files the latest call with writes changed; again goes one call further back.
- Notes: `keep "note"` in the session keeps a short note that the next session, and the context after a
  compaction, are told by the SessionStart hook.
- `rax stop [dir]`: stops the project's host; the next call starts one. After changing RAX's own code, this makes the
  next call run it. The session stays.
- `rax reset [dir]`: archives the project's session and starts an empty one; the project's files stay.
- Knowledge: the model keeps reusable knowledge in `.rax/<topic>.rb` (methods, classes, constants, data), and every
  session loads them at the start. They are ordinary files you can read, edit and commit.

## Development

`make verify` checks the Ruby pin and runs every test on the box Ruby, the containment tests with real guests
included. `make box-escapes` runs the escape suite of the box itself (box/README.md).
