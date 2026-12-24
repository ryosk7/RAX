# frozen_string_literal: true

# Decisions: the person's fixed constraints on this project. Decisions.list prints one line each; Decisions["D-0026"].text;
# Decisions.lines(/MCP/) prints the matching lines; search, active and all return decisions, which show as one line.
#
# This file is where decisions are kept (it replaced docs/decisions/*.md). Each one is the person's: never contradict
# one, and add or change one only with the person's OK. `text` is the decision as the person made it; `replaces`
# says which earlier decisions it replaces and in what (in part unless "all of it").
module Decisions
  Decision = Data.define(:id, :date, :area, :status, :built, :replaces, :text) do
    # The first sentence, without its parenthesis of who and when, at most 120 characters.
    def headline
      first = text.split(/\(|\.\s|:\n|\n\n|\n- /, 2).first.gsub(/\s+/, " ").strip
      first.size > 120 ? "#{first[0, 119]}..." : first
    end

    # The later decisions that replace this one, with what they replace.
    def replaced_by = Decisions.all.filter_map { |d| [d.id, d.replaces[id]] if d.replaces.key?(id) }.to_h

    def to_s
      later = replaced_by.map { |by, what| what == "all of it" ? "replaced by #{by}" : "replaced in part by #{by}" }
      "#{id} (#{[date, status, *later].join(', ')}): #{headline}"
    end
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  STATUSES = %w[active superseded].freeze
  BUILT = %w[none partial done].freeze
  @all = []

  class << self
    def add(id, date:, area:, status:, built:, text:, replaces: {})
      raise ArgumentError, "#{id}: status #{status}" unless STATUSES.include?(status)
      raise ArgumentError, "#{id}: built #{built}" unless BUILT.include?(built)

      @all << Decision.new(id:, date:, area:, status:, built:, replaces: replaces.freeze, text: text.freeze)
    end

    def all = @all.dup
    def [](id) = @all.find { _1.id == id } || raise(KeyError, "no decision #{id}")
    def active = @all.select { _1.status == "active" }
    def search(pattern) = @all.select { _1.text.match?(pattern) }
    # Prints one line per decision.
    def list(decisions = @all)
      puts decisions
      nil
    end

    # Prints each line of the decisions' texts that matches, after the decision's id.
    def lines(pattern, decisions = @all)
      decisions.each { |d| d.text.each_line { |l| puts "#{d.id}: #{l.strip}" if l.match?(pattern) } }
      nil
    end

    # Checks the project against every decision that has a rule, and prints what it checked and each violation.
    # Run it after a change; a violation means the change contradicts a decision, which needs the person's OK.
    def check(root = Dir.pwd)
      found = Rules::ALL.flat_map { |id, rule| Rules.send(rule, root).uniq.map { "#{id}: #{_1}" } }
      puts "checked #{Rules::ALL.keys.join(', ')} (the decisions with a rule) over #{Rules.code(root).size} files: " \
           "#{found.empty? ? 'no violations' : "#{found.size} violations"}"
      puts found
      nil
    end
  end

  # Rules: what a decision forbids, as checks over the project's files. Each returns violations as strings.
  module Rules
    ALL = { "D-0015" => :no_jit, "D-0027" => :no_mcp_server }.freeze
    CODE_DIRS = %w[bin core].freeze

    # The Ruby that rws runs (bin, core): the files these rules read.
    def self.code(root)
      CODE_DIRS.flat_map { Dir.glob("#{_1}/**/*", base: root) }
               .select { File.file?(File.join(root, _1)) && (_1.end_with?(".rb") || _1.start_with?("bin/")) }.sort
    end

    # Every string literal and every constant name in a file, with its line.
    def self.words(root, rel)
      found = []
      walk = lambda do |node|
        case node
        when Ruby::Prism::StringNode then found << [node.unescaped, node.location.start_line]
        when Ruby::Prism::ConstantReadNode, Ruby::Prism::ConstantWriteNode then found << [node.name.to_s, node.location.start_line]
        when Ruby::Prism::ModuleNode, Ruby::Prism::ClassNode then found << [node.constant_path.slice, node.location.start_line]
        end
        node.compact_child_nodes.each(&walk)
      end
      walk.(Ruby::Prism.parse_file(File.join(root, rel)).value)
      found
    end

    # D-0015: the guest runs without a JIT. No JIT flag, JIT variable or JIT enable call in rws's code.
    def self.no_jit(root)
      code(root).flat_map do |rel|
        words(root, rel).filter_map do |word, line|
          "#{rel}:#{line} names #{word.inspect}" if word.match?(/\A--(yjit|zjit|jit)\b|\ARUBY_(YJIT|ZJIT)_ENABLE\z|\A(YJIT|ZJIT)\z/)
        end
      end
    end

    # D-0027: no MCP server and no plugins. No plugin manifest, MCP module, `mcp` command or JSON-RPC in rws's code.
    def self.no_mcp_server(root)
      plugins = %w[.claude-plugin .codex-plugin .agents/plugins hooks/hooks.json skills core/lib/rws/mcp.rb]
                .select { File.exist?(File.join(root, _1)) }.map { "#{_1} exists (a plugin or the MCP server)" }
      plugins + code(root).flat_map do |rel|
        words(root, rel).filter_map do |word, line|
          "#{rel}:#{line} names #{word.inspect}" if word.match?(/\A(Mcp|MCP|mcp|jsonrpc|mcp_servers|mcpServers)\z|::(Mcp|MCP)\b/)
        end
      end
    end
  end
end

Decisions.add "D-0001", date: "2026-12-16", area: "global", status: "active", built: "none", text: <<~'TEXT'
  RAX's architecture (the person, 2026-12-16, after a day of research and measured spikes; the person rejected
  starting from an earlier ChatGPT-written mapping of CRuby internals and asked that designs start from harness
  functions).

  - Ruby's language features themselves are the agent harness: Fiber for suspending at effects and approvals, Prism
    for code intake, method_missing / define_method / singleton classes for capabilities, refinements for per-skill
    API dialects, Binding and objects for session state, ISeq for skill caching, GC.stat and handle_interrupt for
    budgets. RAX is not a separate program that drives Ruby as a tool.
  - Enforcement (policy decisions, secrets, the journal of record) lives outside the VM boundary in a minimal
    trusted core, written in Ruby. Reason, measured on Ruby 4.0.7: code in the same VM rewrote host policy through
    Ruby::Box.main.eval, read host secrets through ObjectSpace, and disabled TracePoint.
  - The agent-side VM is native CRuby 4.0.x under an OS sandbox (bubblewrap + seccomp + cgroup v2 through a
    systemd --user scope + rlimits). Not ruby.wasm: wasm drops Thread, YJIT, fork and C-extension gems, and the only
    qualifying Ruby wasm host (wasmtime-rb 50.0.0) carried unpatched advisories. wasm stays a documented alternative.
  - Replay: external effects and their results must match; divergence fail-stops. A budget cutoff is journaled as an
    abort and the turn's partial state is discarded; recovery restarts the guest and replays the journal with tool
    results served from it.
  - The host is Ruby.
TEXT

Decisions.add "D-0002", date: "2026-12-16", area: "global", status: "active", built: "none", text: <<~'TEXT'
  The design document (then docs/design/rax-design.ja.md, since D-0005 the English docs/design/rax-design.md; version 2.0, peer reviewed twice; 67 findings handled in its
  §18) is the design RAX is built to (the person, 2026-12-16: "implement it as the design recommends").
  The person accepted every recommendation of its §15.2 (U1–U18):

  - U1 production runs the core as a dedicated user and the guest under subuids (one UID per session while the
    subuid range allows); development may use the same UID.
  - U2 seccomp allowlist is required before production (stage S9); v1 ships the denylist with socket/ioctl argument
    filters and ENOSYS for unknown numbers.
  - U3 performance thresholds start from the measured spike values and are fixed after S0.5, S5 and S7.
  - U4 the first provider is Anthropic's Messages API through the official Ruby SDK; model and fallback order are
    chosen from S0.5/S7 measurements.
  - U5 approvals: a local CLI over the daemon's Unix socket, authenticated by SO_PEERCRED; no batch approval in v1;
    a timeout denies.
  - U6 write_unknown effects are allowed with approval.
  - U7 fine-grained information-flow control is deferred; coarse session labels with egress approval are used
    instead, revisited after the AgentDojo measurement (S6).
  - U8 the journal uses RAX's own data model.
  - U9 journals and blobs: kept indefinitely, readable only by the core's operator, until the person sets a period.
  - U10 skill promotion always goes through human review in v1.
  - U11 snapshots are evaluated only after measuring how often long sessions need re-basing.
  - U12 single user; the data model keeps a tenant field.
  - U13 the epoch bundle starts with the standard library and selected pure-Ruby gems; C extensions only when built
    for the epoch's Ruby and added individually.
  - U14 run_ruby's input format is decided by measuring both forms in S0.5b; tool arguments until then.
  - U15 egress is a library inside the worker in v1, a proxy process before production (S9).
  - U16 the ISeq cache is enabled only if S12 measures a load-time gain above the threshold.
  - U17 long conversations are compacted by RAX's own segment switching.
  - U18 the process model (daemon + one worker per session), the epoch-pinned toolchain helper and the official SDK
    are confirmed.

  Also added on the person's request: the LLM-side first wall against prompt injection (design §9.5, M1–M5:
  untrusted content only in tool_result, explicit provenance, JSON-wrapped untrusted strings, a fixed system-prompt
  policy, optional light-model screening measured in S6).
TEXT

Decisions.add "D-0003", date: "2026-12-17", area: "global", status: "active", built: "none", text: <<~'TEXT'
  The LLM provider adapters call each provider's HTTP API directly with the standard library's `Net::HTTP` and read
  the SSE stream themselves; no provider SDK gem (the person, 2026-12-17, asked "does RAX need a gem when it uses
  Ruby's internals?", was shown that the official SDK left the adapter only the HTTP connection and the auth headers,
  and answered "right, since it uses many different LLMs, that was odd").

  - Replaces the choice "B: a thin adapter over the provider's official Ruby SDK" of design §4.3.3 with option C.
  - The core is the minimal trusted part: no provider's SDK and its dependencies go into it. Every provider adapter
    sits on one shared transport (HTTP + SSE) and writes only that provider's request and response shapes.
  - Retries, stream assembly and error classification stay RAX's own (journaled one by one), as before.
  - API drift is caught by the provider contract tests of design §13.4 against recorded responses.
TEXT

Decisions.add "D-0004", date: "2026-12-17", area: "global", status: "active", built: "none", text: <<~'TEXT'
  Two provider adapters on one transport (the person, 2026-12-17, asked "isn't it OpenAI-compatible?", was shown the
  limits of Anthropic's OpenAI compatibility layer, and answered "yes" to the plan below).

  - Claude is called through the native Anthropic Messages API, never the OpenAI compatibility layer: Anthropic's
    documentation calls that layer not production-ready, and it has no prompt caching, returns no thinking, hoists
    every system message to the top and ignores `strict` on tools. RAX depends on prompt caching and on journaling
    provider-native blocks unchanged.
  - Other providers (OpenAI, Gemini, local servers such as llama.cpp, vLLM or Ollama) are reached through one
    OpenAI-compatible Chat Completions adapter.
  - Both adapters sit on the shared Net::HTTP + SSE transport of D-0003. Roadmap S2 builds the transport and the
    Anthropic adapter only; the OpenAI-compatible adapter is its own step (now core-later/S8, D-0005).
TEXT

Decisions.add "D-0005", date: "2026-12-17", area: "global", status: "active", built: "none", text: <<~'TEXT'
  v1 scope cut, and the design in English (the person, 2026-12-17: asked whether the design had grown too many
  features, then "yes" to the cut below; and, on the Japanese design document, "this will be a repository people all
  over the world touch").

  - v1 keeps what goals G1-G3 and the central hypothesis G7 need: the Anthropic provider and conversation journal,
    the walking skeleton with a real LLM, the bubblewrap sandbox with seccomp and cgroup limits, the driver and
    protocol, the Fiber effect layer and deterministic scheduler, a JSONL journal with full-replay recovery and
    divergence fail-stop, simple policy with approval by default for outward effects, idempotent effects, and basic
    budgets. Roadmap: docs/roadmaps/core.md.
  - Simplified in v1: journal integrity is ordering + checksums (no HMAC chain, anchors or encrypted blobs);
    approvals are blocking prompts (no label layer, no durable approval service); effects are deduplicated by
    idempotency key and an unknown outcome goes to the person (no K0-K6 matrix); one session per process (no daemon);
    no toolchain helper (the core records the code's byte digest).
  - Everything else (pins, dialects, world view beyond the minimum, rate limiting across workers, pricing, fallback,
    compaction, the OpenAI-compatible adapter, AgentDojo, skills, UID separation, the seccomp allowlist, the egress
    proxy, MCP, epoch migration, long sessions, the ISeq cache) waits in docs/roadmaps/core-later.md and is
    reconsidered with core/S3's measurements. Goals G5 and G6 leave v1; G4 keeps its basic budgets.
  - The guest and helper directories are created by the steps that first put code in them; core/S1 is done.
  - The canonical design is docs/design/rax-design.md, in English. The Japanese document and research notes leave
    the repository; the measured results the design relies on are kept as an English evidence summary.
TEXT

Decisions.add "D-0006", date: "2026-12-17", area: "global", status: "active", built: "none",
              replaces: {"D-0002" => "U15 (egress) for v1"}, text: <<~'TEXT'
  Corrections to the v1 cut of D-0005 after an independent review found that it broke G3 and weakened G2 (the person,
  2026-12-17: asked whether something important had been cut and the design should be reviewed, then, shown the
  findings and the fixes below, "do it properly").

  - Back in v1, in minimal form:
    - Determinism pins: a per-turn seed (`Random.srand(HMAC(K_seed, turn))` and seeded `Random.new`), with `Time.now`,
      `Process.clock_gettime`, `SecureRandom` and `Random.urandom` turned into recorded effects.
    - Replay compares a digest of the stdout/stderr bytes the core captured on fd 1/2.
    - The world view lists globals, main's instance variables and constants as well as locals, methods and handles,
      and carries a bounded content digest (`fp`).
    - A minimal journal anchor: after each durable fsync the core records `(n, sum)` outside `sessions/`; a durable
      last line is never truncated, and a journal shorter than its anchor is `JournalCorrupt`.
  - G3 is restated with its residual (state deeper than the traversal bound, tmpfs contents), and core/S10's
    acceptance becomes "zero silent false matches outside the documented residual".
  - Egress (replaces D-0002's U15 for v1): there is no egress library in v1. Every adapter takes its destination from
    its own configuration, never from guest arguments. An adapter whose request carries guest-derived bytes over the
    network is at least `:third_party`, so it asks by default; `:none` is refused at registration for such adapters.
    The egress library and proxy are core-later.
  - Every byte the core writes to the terminal goes through the approval sanitizer, and every approval prompt starts by
    resetting the terminal state.
  - core/S3 also measures replay divergence per task, the effects that would ask under the v1 policy defaults, and the
    use of `caps` and `concurrently`; core/S13 re-runs the S3 tasks on the full v1 stack.
  - Capability attenuation (`attenuate`, grant scope and expiry) moves to core-later.
TEXT

Decisions.add "D-0007", date: "2026-12-18", area: "global", status: "active", built: "none", text: <<~'TEXT'
  RAX does not use LLM provider API keys, and its design is reopened for review (the person, 2026-12-18, shown the
  core/S2 report that asked for a spending-capped Anthropic API key: "I won't use API keys", "why does it assume using
  one? wasn't it a design of an intermediate representation for running an LLM?", then, shown that the design puts the
  LLM loop and a provider adapter in the trusted core: "then that design is wrong. I want to review it again").

  - Overrides D-0002's U4 and the parts of D-0003 and D-0004 that have the core call a provider's HTTP API with a key,
    and the "spending-capped provider key" of core/S3, until the review settles what RAX's LLM side is.
  - core/S2 (commit 7b8713a: the Anthropic adapter, the transport and Rax::Conversation) is on hold; whether it stays
    or is reverted follows from the review. No further roadmap step starts before the review ends.
  - Scope of the review (the person, 2026-12-18, answering three questions): what RAX is: "it runs inside Ruby as the
    agent harness"; where the LLM runs: not decided yet; what to keep: the whole design is reviewed, the execution base
    (sandbox, journal and replay, approvals, capabilities) included.
TEXT

Decisions.add "D-0008", date: "2026-12-18", area: "global", status: "active", built: "partial", text: <<~'TEXT'
  Direction of the design review of D-0007, and the Ruby pin (the person, 2026-12-18, "ok" to the proposal below,
  after the 2026 literature survey and a Ruby 4 API survey with checks on the local Ruby).

  - Ruby is pinned to 4.0.10. Reason: 4.0.0-4.0.9 have regexp and string case-conversion vulnerabilities with
    remote-code-execution proofs of concept, fixed in 4.0.10 (ruby-lang.org, 2026-11-18). Built: `.ruby-version`.
  - The Ruby program owns the agent loop; the LLM is a function the program calls, one effect among others
    (`llm.invoke`), so the model behind it can be swapped. The trusted centre is a Fiber effect handler.
  - LLM-written Ruby is never `eval`ed. RAX parses it with Prism and runs only an allowlisted subset with its own
    interpreter, inside the harness process. Reason: measured on Ruby 4.0.7, neither Ractor nor Ruby::Box is a
    security boundary (a non-main Ractor rewrote the main Ractor's policy method, wrote ENV, spawned processes and read
    a secret through /proc/self/mem), and the VM's own memory safety cannot be assumed.
  - Still open: where the LLM runs (D-0007), single user or multi-tenant, what replay must give (recovery, audit or
    fork), and how value is measured. The design document is rewritten to this direction before any further step.
TEXT

Decisions.add "D-0009", date: "2026-12-18", area: "global", status: "active", built: "none",
              replaces: {"D-0001" => "the agent in a sandboxed native CRuby guest", "D-0002" => "the design version 2.0 and its U-items", "D-0003" => "a provider HTTP adapter in the core", "D-0004" => "a provider HTTP adapter in the core", "D-0005" => "the v1 cut of the old design", "D-0006" => "the v1 cut of the old design"}, text: <<~'TEXT'
  The rest of the design review of D-0007 and D-0008, and the rewrite (the person, 2026-12-18, "ok, go ahead with
  rewriting the design document" to the four recommendations below).

  - Where the LLM runs: v1 builds only the model interface. Tests use a scripted model and replay from the journal;
    the first real model is a local one behind an OpenAI-compatible server. No provider API key (D-0007).
  - Users: one user. No multi-tenancy.
  - What replay gives: recovery and audit, from snapshots of the interpreter's session state plus the journal after
    them. Fork and rewind wait.
  - How value is measured: cost (tokens) first, then safety and observability (every effect authorized, journaled and
    explainable). Pass rate is reported but is not the main claim.
  - The design document is rewritten for D-0007, D-0008 and this decision. Superseded where they conflict:
    D-0001 (the agent in a sandboxed native CRuby guest; enforcement outside the VM boundary is replaced by
    enforcement outside the LLM's language), D-0002 (the design version 2.0 and its U-items), D-0003 and D-0004 (a
    provider HTTP adapter in the core), D-0005 and D-0006 (the v1 cut of the old design). Their measured evidence stays.
TEXT

Decisions.add "D-0010", date: "2026-12-18", area: "global", status: "active", built: "none",
              replaces: {"D-0009" => "where the LLM runs"}, text: <<~'TEXT'
  RAX runs inside Claude Code (the person, 2026-12-18: "the user keeps using Claude Code as usual, without noticing;
  inside, it uses Ruby, writes .rb instead of .md, and uses Ruby's runtime to make the LLM perform better", then chose
  the options below).

  - The front is Claude Code, which owns the loop. RAX ships as one Claude Code plugin (an MCP server, hooks and
    skills) that starts by itself once installed; Claude gains a tool that runs RAX Script.
  - What becomes Ruby instead of Markdown: Claude's working notes. Plans, intermediate results and aggregates are kept
    as Ruby variables and functions in RAX's session state, and survive across Claude Code sessions.
  - RAX's own loop and the local model adapter stay: a standalone front with a local model, also used to compare
    performance.
  - Supersedes, where they conflict: D-0009's "where the LLM runs" (the main model is now the one Claude Code runs,
    under the person's subscription, still with no provider API key, D-0007) and the design's rejection of an external
    agent driving RAX through MCP for the first version. The MCP front and persistent state across sessions move from
    the deferred roadmap to the main line.
TEXT

Decisions.add "D-0011", date: "2026-12-18", area: "global", status: "active", built: "none",
              replaces: {"D-0008" => "LLM code runs as an allowlisted Prism subset interpreted by RAX"}, text: <<~'TEXT'
  The LLM's Ruby runs on CRuby (the person, 2026-12-18, on learning that RAX Script is interpreted by RAX and not run
  by CRuby's VM: "that won't do. I didn't check carefully enough. Without CRuby it is meaningless").

  - Code the LLM writes is executed by CRuby itself, with the full language and its standard library, not by an
    interpreter of a Ruby subset.
  - Supersedes D-0008's "LLM code runs as an allowlisted Prism subset interpreted by RAX". Where the code runs, how it
    is contained, and how its state is kept across sessions are reopened for the design; the measured evidence of the
    sandboxed CRuby guest (E1-E7) and of same-VM escapes (E8, E13, E24) stays.
  - S9's numbers measured the subset interpreter and must be measured again on CRuby.
TEXT

Decisions.add "D-0012", date: "2026-12-18", area: "global", status: "active", built: "none", text: <<~'TEXT'
  RAX runs on macOS (the person, 2026-12-18, when shown that the sandboxed CRuby guest of the earlier design used
  Linux-only bubblewrap, seccomp and cgroups: "make it usable on a Mac").

  - macOS is a supported platform for the CRuby guest of D-0011 and the Claude Code plugin of D-0010, not only Linux.
  - How the guest is contained on macOS is for the design; whatever it is must be verified on a real macOS machine,
    not inferred from Linux results.
TEXT

Decisions.add "D-0013", date: "2026-12-18", area: "global", status: "superseded", built: "none", text: <<~'TEXT'
  macOS is verified on the person's own Mac (the person, 2026-12-18, "my own Mac", choosing it over GitHub Actions
  macOS runners for the verification D-0012 requires).

  - macOS checks are delivered as scripts the person runs on their Mac; their output is the evidence. Nothing about
    macOS is reported as verified until such output exists.
TEXT

Decisions.add "D-0014", date: "2026-12-18", area: "global", status: "superseded", built: "none", text: <<~'TEXT'
  The guest CRuby runs with ZJIT, fixed (the person, 2026-12-18: "no, ZJIT fixed", after being shown mixed
  measurements and the proposal to leave the JIT configurable and choose it by measuring on the target machines).

  - The guest always enables ZJIT; YJIT is not offered as an option and the choice is not made by measurement.
  - Known when decided: Ruby 4.0.0's NEWS calls ZJIT faster than the interpreter but not yet as fast as YJIT and advises
    against production use; on a loaded Linux machine ZJIT was the steadiest and the fastest on string processing, slower
    than YJIT on method-heavy code, and once gave no speedup on `fib(30)` for a reason not yet understood
    (docs/research/cruby-harness-features.md, section 7, and the 2026-12-18 interleaved run). Measurements continue to
    be recorded, to report ZJIT's behaviour, not to reopen the choice.
TEXT

Decisions.add "D-0015", date: "2026-12-18", area: "global", status: "active", built: "none",
              replaces: {"D-0014" => "all of it"}, text: <<~'TEXT'
  The guest CRuby runs without a JIT (the person, 2026-12-18, "yes, without JIT", after asking what a JIT has to do
  with the LLM and being told that it only speeds up running the Ruby, while a turn's time is almost all the LLM's).

  - The guest enables neither ZJIT nor YJIT. Supersedes D-0014 (ZJIT fixed).
  - Reasons: a turn's code runs once, so a JIT seldom warms up; the LLM's latency dominates; a JIT takes memory inside the
    guest's memory budget; ZJIT is not production-ready in Ruby 4.0. The time spent running Ruby is recorded every turn;
    a JIT is reconsidered only if that time becomes a significant share of a turn, and CRuby can enable one at runtime.
TEXT

Decisions.add "D-0016", date: "2026-12-18", area: "global", status: "active", built: "none",
              replaces: {"D-0013" => "all of it"}, text: <<~'TEXT'
  macOS is verified on GitHub Actions macOS runners (the person, 2026-12-18: "I made it public. Use a Mac on GitHub
  Actions to check"). Supersedes D-0013 (the person's own Mac).

  - The repository is public, so standard macOS runners cost nothing. macOS checks run as a workflow; its logs are the
    evidence. A hosted runner is a VM with an admin user and its own software, so anything that may differ on an
    ordinary Mac is reported as such.
TEXT

Decisions.add "D-0017", date: "2026-12-19", area: "global", status: "active", built: "none", text: <<~'TEXT'
  How the CRuby guest's session behaves (the person, 2026-12-19, choosing the recommended option of each question
  before the design rewrite).

  - A turn that raises keeps the changes it made before the error, as in an ordinary Ruby REPL. No per-turn fork and
    rollback. (Measured: dropping a failed turn's changes confused a model, E30.)
  - The guest reads the project directly and read-only, writes only its own scratch directory, and has no network.
    Project files are written by Claude Code's own editing tools, with their own approvals, not by the guest.
  - Values that cannot survive a restart (Marshal refuses them: a Proc, a Hash with a default proc, an open file, ...)
    are reported to the LLM after the turn that made them and are dropped on restore. Definitions (methods, classes,
    modules) are always restored by running their code again. No full replay of past turns.
  - One session per project: the git top level, or the working directory outside git. Reopening Claude Code in the same
    project continues it; it can be reset.
  - Consequence, stated to the person with the design: restore no longer re-runs every turn, so the exact replay check
    of D-0009 ("replay proves the journal and the snapshots agree") is dropped. The journal stays the audit record.
TEXT

Decisions.add "D-0018", date: "2026-12-19", area: "global", status: "active", built: "none", text: <<~'TEXT'
  The C9 measurement and the C7 smoke test may run real Claude (the person, 2026-12-19, shown the task set, the
  runs and an estimate from the published prices).

  - C9: the eleven tasks of `experiments/c9/tasks.rb`, the plain and the rax arm, three runs each: 66 runs of
    `claude -p` on Opus 5.5 (estimated 20 to 66 USD in list prices, spent from the person's subscription login).
  - C7: one `claude -p --plugin-dir` smoke test that calls the ruby tool, before the measurement.
  - Nothing beyond these runs without asking again.
TEXT

Decisions.add "D-0019", date: "2026-12-19", area: "global", status: "active", built: "none", text: <<~'TEXT'
  RAX's own loop is the harness again, and Claude is one of its models (the person, 2026-12-19, after C9 showed that
  Claude Code never chose the ruby tool when it was one tool among many).

  - The model acts only by writing Ruby; RAX runs the loop (`rax run`, as in C8). The concept is Ruby as the harness,
    and a plugin tool that Claude Code may or may not call does not test it.
  - A model adapter runs `claude -p` as a language model only: one long-lived process, no tools (`--tools ""`), RAX's
    own system prompt, stream-json in and out. No provider API key is used (D-0007 holds): it runs on the person's
    Claude Code login.
  - The containment, the session, the journal and the local-model adapter stay as they are.
  - The plugin stays as a way in from Claude Code, but G5 is measured as RAX with Claude against Claude Code alone,
    reusing C9's 33 plain runs.
  - Approved spend: about 2 to 3 USD in list prices for checking the adapter (V1, V2) and 11 tasks x 3 runs on
    Opus 5.5 (V3). Nothing beyond without asking again.
TEXT

Decisions.add "D-0020", date: "2026-12-19", area: "global", status: "superseded", built: "none", text: <<~'TEXT'
  How `rax run` brings results back into the project, and how C7 is accepted (the person, 2026-12-19).

  Superseded by D-0021 for the apply step; the C7 point stands. Before that, pending in part: the person said later the same day that they had agreed without understanding what these mean.
  After an explanation they confirmed the C7 point (C7 is done). The apply step waits for their decision; it stays in
  the code meanwhile.

  - The guest still cannot write the project (D-0017 holds). The model writes the files it wants changed under
    `SCRATCH/out/<path relative to the project>` and lists the paths it wants deleted in `SCRATCH/out.delete`. After
    the run, the host shows the changes and writes them into the project only when the person approves (a prompt on a
    terminal, or `--yes` given in advance). Nothing is written otherwise; the staged files stay in SCRATCH.
  - The host refuses any path that leaves the project, goes through a symbolic link, or touches `.git`.
  - C7 is accepted by a real `claude -p --plugin-dir` session in which Claude called the ruby tool and answered right
    (done on 2026-12-19), instead of the person's own install. The person's own install stays welcome but is not a
    criterion. (After D-0019 the plugin is a secondary front.)
TEXT

Decisions.add "D-0021", date: "2026-12-19", area: "global", status: "active", built: "none",
              replaces: {"D-0020" => "the apply step"}, text: <<~'TEXT'
  The LLM's knowledge lives in the project as Ruby files under `.rax/` (the person, 2026-12-19; a hidden directory,
  like `.claude/`, chosen after comparing how other tools keep project knowledge). Replaces the apply step
  of D-0020.

  - What agents used to keep as Markdown notes becomes Ruby: methods, classes, constants and data, in `.rax/*.rb`, in the
    project, where the person can read, edit and version them with git.
  - The guest can write `.rax/` and nothing else in the project; the rest of the project stays read-only (D-0017 holds
    for it).
  - The approved apply step of D-0020 (`SCRATCH/out`, `out.delete`) is dropped.
  - Every new guest loads `.rax/*.rb` in name order before the session is restored; errors are reported, not fatal.
    `.rax` counts towards the scratch quota. Both fronts (`rax run` and the plugin) use it. The hidden session store
    stays. (Details approved by the person as proposed.)
TEXT

Decisions.add "D-0022", date: "2026-12-19", area: "global", status: "active", built: "done", text: <<~'TEXT'
  Improve how the plugin presents the ruby tool to Claude Code, then measure the rax arm of C9 again (the person,
  2026-12-19, choosing this over closing with G5 in Claude Code unshown; estimated about 2.3 USD).

  - C9 found 0 ruby turns: Claude Code defers MCP tools behind its tool search, and a fresh project gets no
    SessionStart text, so the model may never learn the tool is there.
  - The change is limited to what Claude Code shows the model: the MCP server's instructions, the SessionStart text and
    the tool description. The tasks, the checks and the plain arm stay as in C9.
  - One new rax-arm measurement: the eleven C9 tasks, three runs each (33 runs of `claude -p` on Opus 5.5), compared
    with C9's plain arm. It stops itself past 5 USD of reported cost. Nothing beyond this without asking again.
TEXT

Decisions.add "D-0023", date: "2026-12-19", area: "global", status: "active", built: "none", text: <<~'TEXT'
  RAX's direction (the person, 2026-12-19):

  - CRuby runs inside Claude Code and Codex. People keep using those tools as usual and get a more capable, lower-token
    experience.
  - CRuby's own mechanisms are the LLM's mechanisms, and what is kept is kept by Ruby's own mechanisms, not Markdown.
  - RAX is meant to become part of Ruby one day, as irb did; it is designed with that in view.
  - CRuby features set aside so far (for example TracePoint, Ruby::Box, Ractor, ObjectSpace) are judged not only as
    they are today: patches to CRuby that improve them are in scope.
  - The redesign does not compromise. It is proposed to the person before anything is built
    (`docs/design/rax-next.md`).
TEXT

Decisions.add "D-0024", date: "2026-12-19", area: "global", status: "active", built: "partial",
              replaces: {"D-0017" => "the read-only project", "D-0021" => ".rax only", "D-0019" => "rax run and its model clients"}, text: <<~'TEXT'
  The person's answers to `docs/design/rax-next.md` (2026-12-19):

  - Q1: the LLM's Ruby may edit project files. It cannot write `.git/` or anything outside the project. Every write
    is journaled and can be undone, and the client's permission prompt still applies. This replaces D-0017's
    read-only project and D-0021's ".rax only".
  - Q2: `Ruby::Box` is to become what it should be, the boundary itself. CRuby is patched wherever it falls short of
    that. The proposal's "the boundary stays at the OS" is withdrawn.
  - Q3: `rax run` is removed, with its model clients (D-0019's loop). The C8, C10 and C11 results stand as measured.
  - MCP is not the direction either. How the LLM inside Claude Code and Codex reaches CRuby without MCP is still to
    be settled with the person.
TEXT

Decisions.add "D-0025", date: "2026-12-19", area: "global", status: "active", built: "none", text: <<~'TEXT'
  How RAX reaches the LLM, and where its boundary is (the person, 2026-12-19, after the comparison of MCP, shell and
  hooks in Claude Code and Codex):

  - The entry is MCP: one thin `ruby` tool, the same in Claude Code and Codex. Codex's shell sandbox blocks socket
    connections, and its plugins cannot put commands on PATH, so a shell CLI cannot reach a persistent CRuby there.
    When both are offered, models pick an MCP tool (Scale Labs, 2026).
  - On top of it, RAX is a Ruby code mode: within one call, the LLM's Ruby searches, reads, decides, edits and checks,
    and the state stays in the project's CRuby. Hooks only carry context in and out (session start, before
    compaction).
  - `Ruby::Box`, patched where it falls short, is the boundary itself. The OS layer is not kept under it as a second
    wall. Until Box passes the containment tests, the Box-based guest is not what RAX runs on people's projects.
TEXT

Decisions.add "D-0026", date: "2026-12-19", area: "global", status: "active", built: "partial",
              replaces: {"D-0025" => "the entry is MCP"}, text: <<~'TEXT'
  One session, entries per agent (the person, 2026-12-19, after Codex's G5' runs stayed above plain with the MCP
  tool). This replaces D-0025's "the entry is MCP"; the rest of D-0025 stands.

  - Common to every agent: one host process per project owns the project's Ruby session (the box, its image, the
    journal and undo, `.rax/`, the observation). Every entry reaches that same live session over a Unix socket in a
    directory only the user can enter.
  - The common entry is a shell command, `rax ruby`, because every agent CLI can run commands, can let one command
    run outside its sandbox (Codex rules, Claude Code `sandbox.excludedCommands`, Antigravity CLI allow rules) and reads
    AGENTS.md. `rax setup <agent>` writes that one rule and the AGENTS.md lines. The box is the boundary, as for the
    MCP server, which runs outside the agents' sandboxes too.
  - Per agent, only where it pays: Claude Code keeps the MCP `ruby` tool (measured −16% tokens), now a client of the
    same host; hooks where the agent has them.
  - Found while settling this: Codex's sandbox denies `connect()` to Unix sockets unless the whole network is opened
    (`network.enabled`), so its socket allowlist does not help; a prefix rule with `decision = "allow"` runs the
    command outside the sandbox instead [measured with `codex sandbox` and `codex execpolicy check`, Codex 0.174].
TEXT

Decisions.add "D-0027", date: "2026-12-19", area: "global", status: "active", built: "done",
              replaces: {"D-0026" => "Claude Code keeps the MCP ruby tool"}, text: <<~'TEXT'
  No MCP server (the person, 2026-12-19, after G5' through `rax ruby`). This replaces D-0026's "Claude Code keeps the
  MCP `ruby` tool"; the rest of D-0026 stands.

  - The only entry is the shell command `rax ruby` (with `rax undo` and `rax reset`), a client of the project's host.
    With the same tasks it cost fewer tokens than the MCP tool in both agents measured: Claude Code -32.4% against
    plain where the MCP tool gave -16.1%, Codex -12.0% where the MCP server gave +25.6% [experiments/g5p/results.md].
  - No plugins either: the Claude Code and Codex plugins carried the MCP server, the skill and the hook. `rax setup
    <agent>` now writes all of it: the rule or settings that let `rax ruby` run outside the agent's sandbox without a
    prompt, the SessionStart hook and the short guide in AGENTS.md or CLAUDE.md.
  - Why also for Ruby itself: RAX is meant to ship with Ruby as irb does, and a gem that ships with Ruby keeps no
    outside dependencies; an MCP server would either be hand-written and track a fast-moving protocol or pull in the
    `mcp` gem and its dependencies. If a client without a shell needs RAX later, a separate gem (built on the official
    Ruby MCP SDK) can be a client of the same host without changing RAX.
TEXT

Decisions.add "D-0028", date: "2026-12-21", area: "global", status: "active", built: "done",
              replaces: {"D-0025" => "hooks only carry context in and out"}, text: <<~'TEXT'
  The hand-off hook, for those who choose it (the person, 2026-12-21, after the hand-off runs
  [docs/design/ruby-behind.md 28-31]). This widens D-0025's "Hooks only carry context in and out (session start,
  before compaction)"; the rest of D-0025 stands.

  - A UserPromptSubmit hook, installed only with `rax setup claude --handoff`, may ask the model to do a turn in a
    subagent once the context reaches 100k tokens (`RAX_HANDOFF_LIMIT`). It carries one paragraph in and nothing
    else; the default setup does not install it.
  - Measured: long fix tasks at 101k and 131k cost less in 12 of 16 pairs (medians 0.86, 0.81), success kept, a rule
    from an earlier turn kept, turns 54% to 67% slower.
TEXT

Decisions.add "D-0029", date: "2026-12-23", area: "global", status: "active", built: "none", text: <<~'TEXT'
  RAX is a feature of Ruby, built to be merged into Ruby (the person, 2026-12-23: "irb is only one example. I want it
  positioned as a feature taken into Ruby. The intent is to build it so it can be merged into Ruby later, and easily";
  then "yes, let's go with that" to the three layers below). This sharpens D-0023's "RAX is meant to become part of
  Ruby one day, as irb did" [docs/design/ruby-feature.md].

  - Three layers. (1) CRuby: the `rax-box` patches, sent as separate proposals, each with its own reason and tests
    (docs/design/ruby-core-proposals.md). (2) A gem that ships with Ruby: the project's persistent session and what
    it needs, with a Ruby API first and a thin command over it; no dependency outside Ruby, no agent named in it, and
    it answers with values. (3) Outside Ruby: what each agent needs (setup, hooks, the hand-off, instructions,
    formatting for a model) and the experiments; it uses layer 2 and layer 2 never uses it.
  - Layer 1 and 2 are judged by whether they are natural as features of Ruby, not by tokens. Cost and tokens are
    measured in layer 3.
  - Code no layer uses is removed.
TEXT

Decisions.add "D-0030", date: "2026-12-23", area: "global", status: "active", built: "none",
              replaces: {"D-0008" => "Ruby is pinned to 4.0.10"}, text: <<~'TEXT'
  The CRuby patches are made on ruby master, not on v4.0.10 (the person, 2026-12-23, "ok, go ahead", after the
  proposals were checked on master: of six fixes, three were already fixed there another way, and the rest no longer
  apply to it [docs/design/ruby-core-proposals.md]). ruby-core takes changes against master, and box changes fast
  there, so patches kept on a release drift away from what Ruby would merge (D-0029).

  - A branch of the patches on master replaces `rax-box` (v4.0.10). Until that branch passes RAX's `make verify` and
    the containment suite, `rax-box` stays what RAX runs; then bin/rax, doctor, box/build-ruby and `.ruby-version`
    move to it in one change. The master branch is rebased onto a newer master at each step.
  - Before a patch is ported, master's history and bugs.ruby-lang.org are searched for the same problem; a patch
    for one that is fixed, decided otherwise or in progress there is not ported.
  - Where master has decided otherwise, the decision stands and the restricted box makes its own exception. First
    case: master keeps `$stdin`, `$stdout`, `$>` and `$stderr` per ractor, not per box, on purpose (commit aca98ee9c7,
    Bug #21867); a restricted box keeps its own, or code in it would replace the host's.
TEXT

Decisions.add "D-0031", date: "2026-12-24", area: "global", status: "active", built: "none", text: <<~'TEXT'
  Layer 2 (D-0029) is to ship with Ruby as a bundled gem, not a default gem, and its tests stay minitest, run by
  `rake test` (the person, 2026-12-24, "yes, let's decide on that", answering open questions 2 and 3 of
  docs/design/ruby-feature.md section 7).

  - Ruby is moving gems from default to bundled (irb, reline, rdoc and logger are bundled in 4.0, prism on
    master), and a default gem is for what Ruby or RubyGems needs to start; the session is neither.
  - A bundled gem is pinned per Ruby release in `gems/bundled_gems`, and Ruby's CI runs its own tests with
    `rake test` in its directory (`make test-bundled-gems`), so a change in Ruby that breaks layer 2 is seen there.
  - So the gem keeps minitest; it gets a Rakefile whose `test` task runs the same tests as `make verify`.
  - A bundled gem is first an ordinary gem, in its own repository and on rubygems.org. When to publish it is the
    person's choice, and nothing is published before they say so.
TEXT

Decisions.add "D-0032", date: "2026-12-24", area: "global", status: "active", built: "partial",
              replaces: {"D-0031" => "the gem's Rakefile runs the same tests as `make verify`"}, text: <<~'TEXT'
  Layer 3 stays in this repository, and so does layer 2 until the gem is proposed (the person, 2026-12-24: "it means
  nothing unless it works first, so let's go on as it is", answering open question 4 of docs/design/ruby-feature.md
  section 7). Before the gem is proposed, layer 2 moves to a repository of its own: Ruby's CI clones a bundled gem's
  repository, and 38 of the 40 bundled gems on master are under the ruby organization, so agent settings, the
  experiments and box/ must not go with it. When to make that repository is the person's choice.

  - Layer 2 is kept ready to move: its own command, core/exe/rax, runs cli.rb with Ruby::Box on, on the Ruby that
    runs it; its tests (test/core, test/guest, test/containment, with test/support and test/test_helper.rb) run it
    through that command and never bin/rax or agents/; test/core/layers_test.rb checks this.
  - So the gem's `rake test` runs those tests, not all of `make verify`; layer 3's tests stay here.
  - Nothing of this checkout is named in layer 2; bin/rax (agents/lib/rax/agent_cli.rb) says where its box Ruby comes
    from when the Ruby has no restricted box.
TEXT

Decisions.add "D-0033", date: "2026-12-24", area: "global", status: "active", built: "done",
              replaces: {"D-0021" => "the knowledge files are .rax/*.rb", "D-0026" => "the entry is `rax ruby`",
                         "D-0027" => "`rax setup <agent>` writes the settings"}, text: <<~'TEXT'
  Everything is named rws, Ruby Workspace (the person, 2026-12-24: "let's go with rws", then "wouldn't it be cleaner
  to change everything to rws?", and "no need to think of compatibility with the rax days; nothing is released yet").
  It is named as what it is for an LLM: the place where the LLM thinks and works in Ruby, keeping what it found and
  made as Ruby objects outside its context, and getting back only what its code prints. irb's `IRB::WorkSpace` is the
  binding code is evaluated in; this workspace is a project's, it lasts across calls and sessions, and it is
  contained.

  - Layer 2 is built for LLMs (the person, 2026-12-24, "yes, that form"). D-0029's "no agent named in it" means no
    agent product (Claude Code, Codex and the like) is named in layer 2; saying that it is for LLMs is allowed. Layer
    1 stays a Ruby feature for any use, and names neither rax nor rws.
  - Layer 2: gem and command `rws`, module `RWS` (core/lib/rws, core/exe/rws). The gem name was free on rubygems.org
    on 2026-12-24.
  - Layer 3 is the extension of the same command, as RubyGems plugins extend `gem`: the rws command loads every
    rws/extension.rb on the load path or in an installed gem (the host loads none), and agents/lib/rws/extension.rb
    adds `setup`, `hook`, the report for a model and the box Ruby's hint. Its module is `RWS::Agent`. This is no
    agent plugin in D-0027's sense: nothing is installed into an agent.
  - The agent's entry is `rws ruby`, its knowledge is `.rws/*.rb`, its store `~/.local/share/rws` (`RWS_HOME`), and
    the CRuby branch `rws-master`. Nothing reads the rax names: earlier sessions in the rax store are not carried over.
  - Records of what was measured and decided before (experiments/, docs/research/, evidence.md, rax-next.md, the
    roadmaps and the texts of earlier decisions) keep the rax names they were written with.
TEXT

Decisions.add "D-0034", date: "2026-12-24", area: "global", status: "active", built: "done", text: <<~'TEXT'
  The facts of the design are kept as Ruby in .rws/ and checked against the code (the person, 2026-12-24: "let's go
  with this plan", allowing "the facts of the design are kept as Ruby in .rws/ and checked" as a decision). The docs
  had drifted from the code with nothing to notice it; a fact kept as Ruby is checked after every change.

  - .rws/design.rb holds the frames between host and box, the journal's records, the commands and the environment
    variables, each field with what it means. `Design.check` compares them with what Prism reads in the code, checks
    the paths the current docs name and the design sections the code cites, and prints each difference. Run it after
    a change, as `Decisions.check`; test/design_test.rb runs it in `make verify`.
  - Where a table of docs/design/rws-design.md would repeat such a fact, it points to `Design` instead. The design's
    prose, the README, the agents' instructions and the drafts for ruby-core stay Markdown.
  - The records stay Markdown, indexed as Ruby: .rws/evidence.rb sums up each experiment (question, answer, the numbers
    it rests on) and reads the entries of evidence.md and the probes of docs/research; .rws/history.rb holds each
    idea that was tried and stopped, with its result and lesson. `Evidence.check` and `History.check` check that every
    cited id, file and heading exists and that every quoted number stands in its source; test/knowledge_test.rb runs
    them.
TEXT

Decisions.add "D-0035", date: "2026-12-24", area: "global", status: "active", built: "done",
              replaces: {"D-0034" => "The records stay Markdown, indexed as Ruby"}, text: <<~'TEXT'
  The records of what was measured and tried are out of the repository's tree, kept in git history, and what they
  found is Ruby in .rws/ (the person, 2026-12-24: "everything in docs is md; is it needed, why is it still md?",
  "experiments does not need to be in the repository, does it?", then "take them out of the repository (gitignore),
  and delete the scripts that were kept").

  - Out of the tree and in .gitignore: experiments/, docs/research/, docs/roadmaps/ and, of docs/design/, evidence.md,
    fewer-calls.md, rax-memory.md, rax-next.md and ruby-behind.md. They stand in git at e984bd1796cb and before. The
    scripts of experiments/ are deleted; box/gem_paths.rb, which CI runs, moved out of it.
  - .rws/evidence.rb holds each run, entry and probe as Ruby: its question and answer, or its title and result, and
    `source`, the commit and path (and line) where its record stands. .rws/history.rb names its records the same way.
    `Evidence.check` checks the ids the current docs cite; test/knowledge_test.rb checks with `git show` that each
    record stands where its item says, so CI fetches the whole history.
  - docs/design keeps the two that are current: rws-design.md (why rws is built as it is) and ruby-core-proposals.md
    (the drafts for ruby-core).
TEXT
