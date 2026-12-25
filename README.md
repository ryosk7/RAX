# rws

An experimental execution model for LLM agents on CRuby.

rws gives coding agents (Claude Code, Codex, any agent with a shell) one command, `rws`, that runs the Ruby on its
standard input in real CRuby (ruby master with rws's patches) in a persistent session per project. Locals, methods,
classes and constants survive across calls and across agent sessions, and every agent working in a project shares its
session, so the agent can keep its working notes and intermediate data as Ruby values and bring back only what it
needs. The Ruby runs in a restricted `Ruby::Box` of a per-project host process, on a CRuby built with rws's patches
(box/): it reads and edits the project except `.git/`, has no network and starts no process, and every write is
journaled so a call's edits can be undone.

Status: the box guest passes its containment and escape suites on Linux (x86_64) and on macOS 15 and 26 (arm64), in
CI with the box Ruby built from the `rws-master` branch of github.com/ryosk7/ruby. There is no
second wall under the box: a memory-safety bug in CRuby becomes an escape into your account. Do not use it on
projects you care about yet.

Design: [docs/design/rws-design.md](docs/design/rws-design.md).

```
rws <<'EOF'
edit("src/a.c", "old text", "new text")
Dir["src/**/*.c"].sum { |f| File.read(f).scan(/\bname\b/).size }
EOF
```

`edit(path, old, new)` replaces the one place in a file with exactly that text, or raises. The rest is plain Ruby. Codex
keeps heredocs in its sandbox, so there the same is `rws -e '...'`.

The answer says what the agent would otherwise look up next:

- the lines the call changed in files, a change made in many places once (`301 times in 301 files "first_day_of_week" ->
  "week_start", first lang/l1.php:4`), up to about 2,000 characters;
- the shape of large new Arrays and Hashes (`rows: [{"id" => Integer 0..199, "kind" => "a"/"b"}, ...]`), from at most
  1,000 elements of each;
- values that are older than a file they were made from (`recs is older than what it was made from: app.log changed
  since`). This knows the files read with `File` and what builds on it, not those read with `IO.read`.

## Install

Requirements: the CRuby that `box/build-ruby` builds from the `rws-master` branch, ruby master with rws's patches
(installed to `~/dev/cruby/install`, or set `RWS_RUBY` to its `ruby`). `bin/rws` runs it with `RUBY_BOX=1`.

Put `bin/` of a checkout of this repository on PATH and run the setup for your agent:

```
export PATH="/path/to/rws/bin:$PATH"
rws setup claude   # Claude Code
rws setup codex    # Codex
rws doctor
```

`rws setup claude` allows `rws` with code on its standard input and `rws undo` in `~/.claude/settings.json` and
excludes them from the Bash sandbox (the box contains them; Claude Code 2.1.352 still sandboxes every command with a
heredoc, so with that sandbox turned on use `rws -e 'CODE'`), adds the SessionStart hook that tells each session what
the project's session holds, a hook that adds to a `grep` the definitions of the names it searched for where nothing has
shown them yet (at most 1,500 characters, and nothing after other commands), and adds a short section on what `rws` is
for to `~/.claude/CLAUDE.md`. `rws setup codex`
writes `~/.codex/rules/rws.rules`, which lets `rws -e` and `rws undo` run outside Codex's sandbox, the same hook in
`~/.codex/hooks.json` (Codex asks you once to trust it) and the same section in `~/.codex/AGENTS.md`. Running it again
rewrites them in place and keeps your other settings. To try rws in one project first, run `rws setup claude
--project` in it: the entries go into that project's `.claude/settings.local.json` (kept out of git) and the section
into its `CLAUDE.md`. A link to `bin/rws` on PATH works too (`ln -s /path/to/rws/bin/rws ~/.local/bin/rws`). Another
agent needs the same three things: `rws` and `rws undo` run without a prompt and outside its sandbox, `rws hook
session-start` at session start, and the section in its instructions.

There is no MCP server: with the same tasks, agents spent fewer tokens through the shell than through an MCP tool.

## Commands

- `rws doctor`: checks the requirements and runs a contained test turn.
- `rws undo [dir]`: puts back the files the latest call with writes changed; again goes one call further back.
- `rws stop [dir]`: stops the project's host; the next call starts one. After changing rws's own code, this makes the
  next call run it. The session stays.
- `rws reset [dir]`: archives the project's session and starts an empty one; the project's files stay.
- Knowledge: the model keeps reusable knowledge in `.rws/<topic>.rb` (methods, classes, constants, data), and every
  session loads them at the start. They are ordinary files you can read, edit and commit.

## Development

`rake test` checks the Ruby pin and runs every test on the box Ruby, the containment tests with real guests
included. `rake box_escapes` runs the escape suite of the box itself (box/README.md).
