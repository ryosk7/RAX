# RAX

An experimental execution model for LLM agents on CRuby.

RAX gives Claude Code one tool, `ruby`, that runs real CRuby 4.0.10 in a persistent session per project. Locals,
methods, classes and constants survive across calls and across Claude Code sessions, so Claude can keep its working
notes and intermediate data as Ruby values and bring back only what it needs. The Ruby runs in a restricted
`Ruby::Box` of RAX's own process, on a CRuby built with RAX's patches (box/): it reads and edits the project except
`.git/`, has no network and starts no process, and every write is journaled so a call's edits can be undone.

Status: the box guest passes its containment and escape suites on Linux (x86_64) and on macOS 15 and 26 (arm64), in
CI with the box Ruby built from the `rax-box` branch of github.com/ryosk7/ruby. There is no
second wall under the box: a memory-safety bug in CRuby becomes an escape into your account. Do not use it on
projects you care about yet.

Design: [docs/design/rax-design.md](docs/design/rax-design.md).

## Install

Requirements: the CRuby 4.0.10 that `box/build-ruby` builds from the `rax-box` branch (installed to
`~/dev/cruby/install`, or set `RAX_RUBY` to its `ruby`). `bin/rax` runs it with `RUBY_BOX=1`.

In Claude Code:

```
/plugin marketplace add ryosk7/RAX
/plugin install rax@rax
```

In Codex, from a checkout of this repository, put `bin/` on PATH and run `rax setup codex`. It writes
`~/.codex/rules/rax.rules`, which lets `rax ruby` run outside Codex's sandbox (the box contains it), and a short
section of `~/.codex/AGENTS.md` that says what `rax ruby` is for. Codex then calls `rax ruby -e '...'` from its
shell and reaches the same session as Claude Code's ruby tool (D-0026). The MCP server and the plugin are not needed
there: with them Codex spent more turns (experiments/g5p/results.md). Add the session summary with an entry in
`~/.codex/hooks.json` (Codex runs no plugin hooks, and asks you once to trust this one):

```
export PATH="/path/to/RAX/bin:$PATH"
rax setup codex
```

```json
{ "hooks": { "SessionStart": [ { "hooks": [
  { "type": "command", "command": "/path/to/RAX/bin/rax hook session-start", "timeout": 10 } ] } ] } }
```

In Claude Code the plugin's ruby tool is the entry. To reach the same session from Claude Code's shell as well,
run `rax setup claude`: it allows `rax ruby` and `rax undo` in `~/.claude/settings.json`, excludes them from the
Bash sandbox, and adds the same short section to `~/.claude/CLAUDE.md`.

Then check the host:

```
~/.claude/plugins/cache/rax/rax/*/bin/rax doctor
```

To let Claude use the tool without a prompt each time, allow `mcp__plugin_rax_rax__ruby` in `/permissions`.
`ruby_undo` and `ruby_reset` keep asking.

## Commands

- `rax doctor`: checks the requirements and runs a contained test turn.
- `rax undo [dir]`: puts back the files the latest call with writes changed; again goes one call further back.
- Notes: `keep "note"` in the session keeps a short note that the next session, and the context after a
  compaction, are told by the SessionStart hook.
- `rax reset [dir]`: archives the project's session and starts an empty one; the project's files stay.
- Knowledge: the model keeps reusable knowledge in `.rax/<topic>.rb` (methods, classes, constants, data), and every
  session loads them at the start. They are ordinary files you can read, edit and commit.

## Development

`make verify` checks the Ruby pin and runs every test on the box Ruby, the containment tests with real guests
included. `make box-escapes` runs the escape suite of the box itself (box/README.md).
