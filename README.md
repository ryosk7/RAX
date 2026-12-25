# rws

A persistent, contained Ruby session for coding agents. Experimental, and it needs a CRuby built with rws's patches
([Install](#install)).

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

## With and without rws

Claude Code 2.1.352 with Claude Opus 5.5, three runs of each task without → with rws `a902d86`, on 2026-12-25:

| Task | Right | Round trips | Cost |
|---|---|---|---|
| Carbon, PHP: move two keys in hundreds of locale files | 2/3 → 3/3 | 20.0 → 16.0 | $0.46 → $0.33 |
| jq, C: change the argument order of four functions, over two sessions | 3/3 → 3/3 | 14.0 → 12.0 | $0.56 → $0.42 |
| Request logs: other questions about the same data in five sessions | 3/3 → 3/3 | 24.3 → 20.0 | $0.65 → $0.54 |
| Carbon, PHP: a bug fix (`briannesbitt__carbon-3005`) | 3/3 → 3/3 | 19.7 → 16.0 | $0.45 → $0.41 |
| jq, C: a bug fix (`jqlang__jq-2750`) | 3/3 → 3/3 | 13.7 → 13.7 | $0.40 → $0.39 |
| axum, Rust: a bug fix (`tokio-rs__axum-734`) | 3/3 → 3/3 | 8.3 → 8.0 | $0.16 → $0.17 |
| Request logs: one report | 3/3 → 3/3 | 4.0 → 5.0 | $0.12 → $0.14 |
| Sum of the means | 20/21 → 21/21 | 104.0 → 90.7 (-13%) | $2.80 → $2.40 (-14%) |

The tasks, how they are graded and the logs of every run in the table are in
[rws-bench](https://github.com/ryosk7/rws-bench).

It helps where an agent changes many places or comes back to the same data, and makes no clear difference to a small bug
fix or a single report. What to know before relying on these numbers:

- The sums of round trips and cost differ by more than chance explains (p about 0.01 or less, permutation test). Three
  runs are too few to say so of one task. Time fell by 5%, within the noise.
- The number of right answers shows no difference: the one wrong run failed only a test about the current time, and had
  everything else right.
- rws was improved while watching these same tasks, and four of the seven were written for this benchmark; the bug
  fixes are from SWE-bench Multilingual. Tasks it has never seen may gain less.
- Cost depends on how the prompt cache was hit, most of all in the jq change over two sessions. Without that task, cost
  fell by 12%.

## Install

The gem alone is not enough: rws runs on ruby master with rws's patches, which `box/build-ruby` builds from the
`rws-master` branch of github.com/ryosk7/ruby. Building it needs git, a C compiler, make, a Ruby to start from, and

- Debian and Ubuntu: `autoconf bison pkg-config rustc libyaml-dev libssl-dev libffi-dev zlib1g-dev libgmp-dev`
- macOS, from Homebrew: `autoconf bison gmp libyaml openssl@3`, and Rust. Homebrew's bison has to come first on PATH, and
  `CONFIGURE_ARGS` has to name the libraries, as [the CI workflow](https://github.com/ryosk7/rws/blob/main/.github/workflows/verify.yml) does.

```
gem install rws
"$(gem contents rws | grep box/build-ruby)"   # builds the Ruby it needs, from source, into ~/dev/cruby/install
rws setup claude   # Claude Code
rws setup codex    # Codex
rws doctor
```

Where that Ruby is installed somewhere else, set `RWS_RUBY` to its `ruby`.

After updating the gem, run the setup again: the agent's settings name the installed version's files. Fixes to the Ruby
come only with a new build: run `box/build-ruby` again, which first brings its source up to date, then `rws stop` in the
projects whose session is running. To run a checkout of this repository instead, put its `bin/` on PATH (`export PATH="/path/to/rws/bin:$PATH"`).

`rws setup claude` writes to `~/.claude`:

- `settings.json`: `rws` with code on its standard input, `rws -e`, `rws --timeout` and `rws undo` run without a prompt
  and outside the Bash sandbox, as the box contains them. (Claude Code 2.1.352 still sandboxes every command with a
  heredoc: with that sandbox turned on, use `rws -e 'CODE'`.)
- `settings.json`: a SessionStart hook that tells each session what the project's session holds, and a hook that adds to a
  `grep` the definitions of the names it searched for where nothing has shown them yet (at most 1,500 characters, and
  nothing after other commands).
- `CLAUDE.md`: a short section on what `rws` is for.

`rws setup codex` writes to `~/.codex`: `rules/rws.rules`, which lets `rws -e` and `rws undo` run outside Codex's
sandbox, the SessionStart hook in `hooks.json` (Codex asks you once to trust it), and the same section in `AGENTS.md`. The
hook for `grep` is for Claude Code only.

Running either again rewrites its entries in place and keeps your other settings. To try rws in one project first, run
`rws setup claude --project` in it: the entries go into that project's `.claude/settings.local.json` (kept out of git)
and the section into its `CLAUDE.md`. A link to `bin/rws` on PATH works too (`ln -s /path/to/rws/bin/rws
~/.local/bin/rws`). Another agent needs three things: `rws` and `rws undo` run without a prompt and outside its
sandbox, `rws hook session-start` at session start, and the section in its instructions.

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

## License

MIT, see [LICENSE](LICENSE).
