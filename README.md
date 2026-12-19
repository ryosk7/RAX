# RAX

An experimental execution model for LLM agents on CRuby.

RAX gives Claude Code one tool, `ruby`, that runs real CRuby 4.0.10 in a persistent session per project. Locals,
methods, classes and constants survive across calls and across Claude Code sessions, so Claude can keep its working
notes and intermediate data as Ruby values and bring back only what it needs. The Ruby runs in a separate process
that the operating system contains: it reads the project, writes only its own scratch directory, has no network and
starts no process (bwrap, seccomp and a systemd scope on Linux; sandbox-exec on macOS).

Design: [docs/design/rax-design.md](docs/design/rax-design.md).

## Install

Requirements: Ruby 4.0.10, and on Linux bubblewrap, a systemd user instance with cgroup delegation, and
unprivileged user namespaces. macOS 15 and 26 are tested.

In Claude Code:

```
/plugin marketplace add ryosk7/RAX
/plugin install rax@rax
```

Then check the host:

```
~/.claude/plugins/cache/rax/rax/*/bin/rax doctor
```

To let Claude use the tool without a prompt each time, allow `mcp__plugin_rax_rax__ruby` in `/permissions`.
`ruby_reset` keeps asking.

## Commands

- `rax doctor`: checks the requirements and runs a contained test turn.
- `rax reset [dir]`: archives the project's session and starts an empty one.
- `rax run --claude opus "task"`: RAX's own loop, where the model acts only by writing Ruby. `--claude MODEL` uses
  `claude -p` on your Claude Code login as a tools-free model (no API key); `--base-url URL --model NAME` uses a local
  OpenAI-compatible server.
- Knowledge: the Ruby session can write one place in your project, `.rax/`. The model keeps reusable knowledge
  there as Ruby files (`.rax/<topic>.rb`: methods, classes, constants, data), and every session loads them at the
  start. They are ordinary files you can read, edit and commit; the rest of the project stays read-only to Ruby.

## Development

`make verify` checks the Ruby pin and runs every test, the containment tests with real guests included. The
macOS suite runs in GitHub Actions on macos-15 and macos-26.
