# C9 protocol (fixed before the first run; runs only after the person's OK)

C9 measures the central claim of design goal G5 in Claude Code itself: do the same tasks cost fewer tokens with the
RAX plugin than without it, at no worse success rate?

## Tasks and oracles (`tasks.rb`)

- Seven of S9's tasks that only use files (t01, t02, t04, t05, t06, t08, t10), with S9's checks unchanged. Their
  files are written into the project; the checks read the project after the run.
- Four repository tasks over a fixture: the 728 `.rb` files of the pinned Ruby 4.0.10's standard library, copied
  under `lib/`. Their oracles are computed by `tasks.rb` from the same files the run sees: r1 counts files with a
  frozen-string-literal comment, r2 names the three files with the most `def` lines, r3 counts non-empty lines
  under `lib/net/`, r4 writes the `path:line` list of TODO and FIXME comments.
- Every prompt ends with: "Work in the current directory. Your final reply is your answer."

## Setup (both arms)

- `claude -p PROMPT --output-format json --model MODEL --setting-sources project --no-session-persistence
  --settings '{"autoMemoryEnabled":false,"disableClaudeAiConnectors":true}' --disallowedTools <the person's own MCP
  servers> --allowedTools Read,Write,Edit,Glob,Grep,Bash`, in a fresh git repository per run, with a fresh
  `$RAX_HOME`. The person's own settings, hooks, plugins, connectors and memory are not loaded and their own MCP
  servers' tools are hidden, so both arms see the same Claude Code. (`--strict-mcp-config` is not used: it also drops
  the plugin's server, as the first smoke test showed.)
- Each arm stops itself past 40 USD of reported cost.
- rax arm: the same, plus `--plugin-dir <this repository>` and `mcp__plugin_rax_rax__ruby` in the allowed tools.
- The model, the number of repeats and the task set are the ones the person approved; they are recorded with the
  results.

## Metrics per run

Success (every check passes and the run did not end in an error), turns, input, cache-creation, cache-read and
output tokens and the cost Claude Code reports, wall seconds.

## Criteria

1. G5 holds in Claude Code if the rax arm's success count is at least the plain arm's and its total tokens
   (input + cache creation + cache read + output) are lower, summed over all runs.
2. Tokens are also compared weighted by price (the reported cost), because cache reads are cheap.
3. If the rax arm costs more, the per-task numbers decide what is sent back first: the tool description, the
   SessionStart summary, the skill, or the observation size (design 7.4, 10).
