# Ruby-ecosystem references cited by the RAX design doc: existence check (as of 2026-12-16)

Method: rubygems.org API (`/api/v1/gems/<name>.json`, `/api/v1/search.json`), GitHub API (repo metadata, releases, READMEs), official docs (rubyllm.com, temporal.io, docs.temporal.io), Wikipedia for MagLev. Strict name matching; near-matches are listed separately.

## Q1. Verdict table

### Takeaway
None of the items is fully made up. Every name matches a real project except "Harnas", which turned out to be a Python-hosted spec with a Ruby reference implementation. Two items are "exists but different": RubyLLM's built-in code execution is not a Ruby-only code mode (it uses an OS-level sandbox), and the "Omakase" gem with that exact name is an empty 2013 placeholder (the agent framework is `omakase-agents`). Most of these projects are very young (2026), single-maintainer and have few stars. Only RubyLLM, DSPy.rb, Temporal sdk-ruby, mruby and ruby.wasm are established.

| Item | Verdict | Repo / gem | Maintainer | Latest release / activity | What it actually is |
|---|---|---|---|---|---|
| RubyLLM | EXISTS | github.com/crmne/ruby_llm, gem `ruby_llm` | Carmine Paolino | v2.2.3, 2026-11-18; repo pushed 2026-12-16; about 4.5k stars | Multi-provider Ruby LLM framework with chat, tools, agents, code execution and skills |
| "RubyLLM Code Mode" | EXISTS (third-party gem, not part of RubyLLM core) | github.com/juneira/ruby_llm-code_mode, gem `ruby_llm-code_mode` | Juneira / Marcelo Junior | 0.6.0, 2026-11-02; 5 stars | A RubyLLM tool that runs model-written **Ruby** in a ruby.wasm sandbox (SecurityBox). Host tools and MCP tools can be called from inside it |
| RubyLLM built-in code execution (`with_code_execution`) | EXISTS BUT DIFFERENT from "code mode" | rubyllm.com/code-execution | crmne | in 2.2.x docs | `run_code` tool for Ruby, Python, JS and shell, run in an OS-level sandbox (the `mxc` gem: Bubblewrap, Seatbelt or Windows ProcessContainer) |
| DSPy.rb | EXISTS | github.com/vicentereig/dspy.rb, gem `dspy` | Vicente Reig Rincón de Arellano | 1.0.2, 2026-07-18; repo pushed 2026-11-11; 241 stars | Ruby port of DSPy: typed (Sorbet) signatures, modules, ReAct, optimizers. CodeAct lives in the separate gem `dspy-code_act` |
| RLM.rb | EXISTS | github.com/dpaluy/rlm-rb, gem `rlm-rb` | David Paluy | 0.2.0, 2026-05-15; last push 2026-05-16; 0 stars | Recursive Language Model runtime: REPL loop, recursive sub-LM calls, pluggable sandboxes |
| Omakase (LLM/agent) | EXISTS BUT DIFFERENT name: the gem is `omakase-agents` (repo esshka/omakase). The gem `omakase` itself is a 2013 "Coming soon" placeholder | github.com/esshka/omakase | "eugeny" (esshka) | 0.4.0, 2026-09-25; 9 stars | About 800 lines on top of RubyLLM. An agent is a Ruby object; the model writes Ruby that is `instance_eval`'d on the agent |
| Gemlings | EXISTS | github.com/khasinski/gemlings, gem `gemlings` | Chris Hasiński | 0.4.0, 2026-03-30; 17 stars | smolagents-style CodeAgent that writes and runs Ruby |
| Harnas | EXISTS BUT DIFFERENT: no Ruby gem by that name. It is a language-neutral **spec** (repo in Python) with a Ruby reference implementation | github.com/Tedo-ai/harnas, github.com/Tedo-ai/harnas-ruby | Tedo-ai org (no individuals named) | spec v0.22.0 "in development"; both repos last pushed 2026-08-05; 0 stars | Agent-harness spec built on an append-only event Log with projections to provider wire formats and conformance fixtures |
| SecurityBox | EXISTS | github.com/juneira/security_box, gem `security_box` | Marcelo Junior (juneira) | 0.7.0, 2026-11-02; 3 stars | Runs untrusted **CRuby 4.0** code in ruby.wasm (wasip1) on wasmtime. Enforces fuel, time and memory limits and supports host RPC |
| Temporal Ruby SDK | EXISTS | github.com/temporalio/sdk-ruby, gem `temporalio` | Temporal Technologies | 1.13.0, 2026-12-08; GA since 2025-10-01 | Full Temporal SDK. Workflows run on a deterministic Fiber scheduler, with TracePoint illegal-call detection |
| MagLev | EXISTS (discontinued) | github.com/MagLev/maglev (archived) | GemTalk Systems | last listed version 1.2.0 Alpha 4 (2013-05-17); last commit 2022-06-17 (dependabot); archived | Ruby on the GemStone/S VM with transparent, ACID, shared persistent object graph |
| mruby | EXISTS | github.com/mruby/mruby | mruby org (Matz et al.) | 4.1.1, 2026-12-09; about 5.6k stars | Embeddable lightweight Ruby |
| Kobako | EXISTS | github.com/elct9620/kobako, gem `kobako` | Aotokitsuruya (elct9620) | 0.35.0, 2026-12-11; 21 stars | mruby in Wasm (wasmtime), in process, with host "Services" injected as capabilities |
| ruby.wasm | EXISTS | github.com/ruby/ruby.wasm, gem `ruby_wasm` | Yuta Saito (ruby org) | gem 2.10.1 (2026-08-01); GitHub snapshot release 2026-12-16-a | CRuby ported to wasm32-wasip1 (WASI) and to the browser/JS |

### Cited Findings
- rubygems API metadata (versions, dates, authors, descriptions) was checked live for every gem above. Sample pages: [ruby_llm](https://rubygems.org/gems/ruby_llm), [ruby_llm-code_mode](https://rubygems.org/gems/ruby_llm-code_mode), [dspy](https://rubygems.org/gems/dspy), [rlm-rb](https://rubygems.org/gems/rlm-rb), [omakase-agents](https://rubygems.org/gems/omakase-agents), [omakase](https://rubygems.org/gems/omakase), [gemlings](https://rubygems.org/gems/gemlings), [security_box](https://rubygems.org/gems/security_box), [temporalio](https://rubygems.org/gems/temporalio), [kobako](https://rubygems.org/gems/kobako), [ruby_wasm](https://rubygems.org/gems/ruby_wasm), [enclave](https://rubygems.org/gems/enclave), [mxc](https://rubygems.org/gems/mxc)
- The rubygems name lookups for `harnas`, `securitybox` and `security-box` all return not-found. The only correct spelling is `security_box`. — [rubygems.org](https://rubygems.org/gems/security_box)
- The gem `omakase` 0.0.2 (2013-03-12, Josh Owens) has the description "Coming soon". — [rubygems omakase](https://rubygems.org/gems/omakase)
- The RubyLLM gem description reads: "grow from a single call to production agents that run code in a sandbox, follow skills, and resume across jobs". — [rubygems ruby_llm](https://rubygems.org/gems/ruby_llm)

### Inferences
- In the design doc, "RubyLLM Code Mode" most likely points to `juneira/ruby_llm-code_mode`, a five-star third-party gem, and not to an official RubyLLM feature. Citing it as a RubyLLM capability would overstate its standing.
- The cluster of LLM-agent projects that run Ruby code is real but immature. Apart from RubyLLM and DSPy.rb, these are one-maintainer projects with 0–53 stars.

### Gaps
- I did not check download trends or issue activity beyond the repo `pushed_at` dates.

## Q2. RubyLLM and "Code Mode": Ruby or Python? How is it sandboxed?

### Takeaway
There are two separate things. (a) RubyLLM core's `with_code_execution` runs **Ruby, Python, JavaScript or shell** in an OS-process sandbox from the `mxc` gem (Bubblewrap, Seatbelt or ProcessContainer). Each call starts in a fresh directory, and nothing but files carries over between calls. The docs do not present it as "code mode", meaning tools called from inside code. (b) The third-party `ruby_llm-code_mode` runs **Ruby only** (CRuby 4.0 in ruby.wasm under wasmtime via SecurityBox). It is true code mode: sandboxed code calls host RubyLLM tools and MCP tools through blocking RPC.

### Cited Findings
- `run_code` supports `:ruby`, `:python`, `:javascript` and `:shell`. Ruby and shell are the defaults. The sandbox "cannot read your project, your home directory, or your secrets". Network access is off unless the sandbox allows it. The default timeout is 120 s. RubyLLM "never falls back to running code outside a sandbox". — [rubyllm.com/code-execution](https://rubyllm.com/code-execution/)
- The sandbox library is `MXC::Sandbox`. `mxc` is "An unofficial Ruby binding to Microsoft's MXC. Run commands in Bubblewrap, Seatbelt or Windows ProcessContainer sandboxes", and its author is Carmine Paolino, the RubyLLM author. Latest version 0.5.0, 2026-12-10. — [rubyllm.com/code-execution](https://rubyllm.com/code-execution/), [rubygems mxc](https://rubygems.org/gems/mxc)
- "Each call gets a new, empty run directory, which RubyLLM removes when the call ends". Only files persist, through attachments or a file store. — [rubyllm.com/code-execution](https://rubyllm.com/code-execution/)
- The RubyLLM README lists "Code execution: Let the model run Ruby, Python, JavaScript, and shell in a sandbox on your servers" and "Skills: … Agent Skills format with `with_skills`". — [crmne/ruby_llm README](https://github.com/crmne/ruby_llm)
- `ruby_llm-code_mode`: "The model writes Ruby; the code runs as a fresh Ruby 4.0 process inside a WebAssembly sandbox (ruby.wasm + wasmtime) with no network, no threads, no subprocesses and no access to the host filesystem — except the folders you explicitly mount". Host tools are called with `SB.call("notes", note: ...)`, and MCP servers bound with `mcps` can also be called. "no state carried over between runs". — [juneira/ruby_llm-code_mode](https://github.com/juneira/ruby_llm-code_mode)
- RubyLLM releases: v2.2.0 on 2026-11-10, v2.2.3 on 2026-11-18. — [GitHub releases](https://github.com/crmne/ruby_llm/releases)

### Inferences
- If the design doc says RubyLLM's code execution is "Python", that is partly wrong. Core supports Ruby (a default) as well as Python, JS and shell. Neither variant keeps a live Ruby heap or object state between calls, which is the gap RAX would fill.

### Gaps
- I did not find which RubyLLM version introduced `with_code_execution`, or the exact mechanism behind "resume across jobs". The docs point to the Rails guide and `requires_approval`/`ask_later`/`step`; see [rubyllm.com/rails](https://rubyllm.com/rails/).

## Q3. DSPy.rb, RLM.rb, Omakase, Gemlings, Harnas: what they do and how they relate to RAX

### Takeaway
All of them are real, and several already do "code-as-action in Ruby". Gemlings (smolagents-style, with persistent variables across steps), Omakase (model-written Ruby `instance_eval`'d on the agent object, Marshal for resume, SKILL.md skills), DSPy.rb's `dspy-code_act` (explicitly unsandboxed) and RLM.rb (REPL with pluggable sandboxes) all do it. The sandboxing in most of them is weak: in-process eval, fork, subprocess, or an explicit "not a sandbox".

### Cited Findings
- DSPy.rb: "The Ruby framework for programming—rather than prompting—language models", with typed signatures. v1.0.2 was released 2026-07-18. — [rubygems dspy](https://rubygems.org/gems/dspy), [vicentereig/dspy.rb](https://github.com/vicentereig/dspy.rb)
- The `dspy-code_act` gem (1.0.3, 2026-07-18) describes "Think-Code-Observe agents that synthesize and execute Ruby code dynamically". Its README says: "The current implementation evaluates model-generated Ruby inside the application process. It does not provide a sandbox, permission boundary, resource isolation…" — [rubygems dspy-code_act](https://rubygems.org/gems/dspy-code_act), [dspy.rb code_act README](https://github.com/vicentereig/dspy.rb/tree/main/lib/dspy/code_act)
- RLM.rb: "a Ruby runtime spine for Recursive Language Models… RubyLLM provider access, a dspy.rb signature adapter, the recursive prompt loop… recursive sub-LM calls". Its sandboxes are `RLM::Sandbox::Subprocess`, `Docker`, `Remote` and `Wasm`, all marked "Ready", plus `UnsafeInProcess` for dev/test. The 0.2.0 docs say the Rails integration is not yet implemented. — [dpaluy/rlm-rb](https://github.com/dpaluy/rlm-rb), [gemdocs rlm-rb 0.2.0](https://gemdocs.org/gems/rlm-rb/0.2.0/)
- An unrelated near-match, `rubyrlm`, is another Ruby RLM implementation (Gemini backend, Ruby REPL). — [ruby-toolbox rubyrlm](https://www.ruby-toolbox.com/projects/rubyrlm)
- Omakase (`omakase-agents`): "an agent is an object. Its fields are state, its methods are what the model can call, and the methods it declares without a body are written by the model at runtime". It has a `:code_act` strategy. Skills: "A skill is a directory with a SKILL.md — the same YAML front matter Claude Code and friends use". Persistence: "persisting a run is persisting the object": `Marshal.dump(agent)` into Redis, then `Marshal.load` to resume. On safety: "Generated code runs with `instance_eval` in your process". `Omakase::Executor::Subprocess` exists, but the README says it is not "A sandbox. The child can still reach what this process can." — [esshka/omakase README](https://github.com/esshka/omakase)
- Gemlings: "Your LLM writes and executes Ruby code -- not JSON blobs. Tool calls are method calls, variables persist between steps… Inspired by smolagents". The executor is `:fork` (MRI), `:thread` (JRuby) or `:box` (Ruby 4.0+). "On Ruby 4.0+ with `RUBY_BOX=1`, the `:box` executor adds namespace isolation via `Ruby::Box`." — [khasinski/gemlings](https://github.com/khasinski/gemlings)
- Harnas: "A spec-first, language-portable specification for LLM agent harnesses". Its model is an append-only Log of typed Events, with provider requests as Projections of the Log and Mutation Events for compaction and retraction. `Tedo-ai/harnas-ruby` is listed as the reference implementation ("75/75 conformance fixtures" in the GitHub description; the spec README says 78/78). — [Tedo-ai/harnas](https://github.com/Tedo-ai/harnas), [Tedo-ai/harnas-ruby](https://github.com/Tedo-ai/harnas-ruby)
- Near-matches for "Harnas" that are not the same thing: `agent-harness` (Bart Agapinan, 0.46.9, 2026-11-23), a unified interface for driving CLI coding agents such as Claude Code and Cursor; and `harness` (2014), a metrics gem. — [rubygems agent-harness](https://rubygems.org/gems/agent-harness), [rubygems harness](https://rubygems.org/gems/harness)
- Related projects not on the list: Enclave (Brad Gessler / rubymonolith, 0.2.0, 2026-02-27, 53 stars) "Embeds MRuby as an in-process sandboxed Ruby execution environment. Provides a stateful REPL interface for AI agents". It offers opt-in `timeout:` and `memory_limit:` and has no limits by default. — [rubymonolith/enclave](https://github.com/rubymonolith/enclave). `agent_sandbox` offers Docker/E2B backends with RubyLLM adapters. — [ruby-toolbox agent_sandbox](https://www.ruby-toolbox.com/projects/agent_sandbox)

### Inferences
- Omakase is the closest prior art to RAX's "persistent objects + code-as-action + skills" idea, because the agent is a live Ruby object, Marshal is used for resume, and skills come from SKILL.md. It does this in-process, with no sandbox and no durability guarantees.
- The Log-plus-projections design in Harnas is relevant to RAX's durable-execution or replay story as a data model, independent of language.
- Gemlings' `:box` executor shows that `Ruby::Box` (Ruby 4.0 namespaces) is already used as a light isolation layer. By its own description that is namespace isolation, not a security boundary.

### Gaps
- I did not look at Gemlings' fork-executor security properties or the RLM.rb Wasm sandbox implementation in detail. Star counts are a snapshot taken on 2026-12-16.

## Q4. Sandboxing Ruby: SecurityBox, mruby/Kobako, ruby.wasm

### Takeaway
Ruby code can be sandboxed today with host-provided functions in two ways. One is **CRuby 4.0 on ruby.wasm/WASI under wasmtime** (SecurityBox), which adds a custom `sb`/`call` wasm import for host RPC. The other is **mruby on Wasm** (Kobako, which injects capability "Services") or in-process mruby (Enclave). Both Wasm-based sandboxes boot a fresh instance per eval and keep no state between runs, which conflicts with RAX's live-object goals. Kobako had a full sandbox-escape CVE.

### Cited Findings
- SecurityBox: "Guest code runs inside a WebAssembly module compiled to `wasm32-unknown-wasip1`, so it has no access to the host filesystem, no network, no processes, no threads and no sockets. The host controls CPU (fuel), wall-clock time (epoch interruption), memory and output size". The `sb_rpc` gem "declares the `sb`/`call` wasm import used by the host RPC channel". Host RPC is blocking, with at most 1000 calls per eval and 1 MiB per response. "One wasm process per `#eval` means zero residual state between executions." The prebuilt image is about 52 MB. Host requires Ruby >= 4.0. — [juneira/security_box](https://github.com/juneira/security_box)
- Kobako: "runs untrusted mruby scripts in an in-process Wasm sandbox… A script reaches no host memory, file, network, or credential you did not hand it". It uses wasmtime plus mruby with MessagePack host/guest RPC, and a Rust SDK is also offered. — [elct9620/kobako](https://github.com/elct9620/kobako), [rubygems kobako](https://rubygems.org/gems/kobako)
- CVE-2026-55107: in Kobako from 0.1.0 up to (not including) 0.9.1, "a guest mruby script… can execute arbitrary Ruby in the host process, fully escaping the sandbox". — [OSV CVE-2026-55107](https://osv.dev/vulnerability/CVE-2026-55107)
- mruby: active, release 4.1.1 on 2026-12-09. — [mruby releases](https://github.com/mruby/mruby/releases)
- ruby.wasm: "a collection of WebAssembly ports of the CRuby… running Ruby applications in browsers, WASI compatible WebAssembly runtimes, and Edge Computing platforms". It ships `ruby-4.0-wasm32-unknown-wasip1-full` builds and `rbwasm pack` for bundling apps, and the npm packages `@ruby/4.0-wasm-wasi` include JS interop. — [ruby/ruby.wasm](https://github.com/ruby/ruby.wasm)

### Inferences
- "Can ruby.wasm run as a sandbox with host-provided functions?" Yes. SecurityBox shows it: you statically link a guest extension that declares a wasm import, and the wasmtime host provides it. Stock ruby.wasm documents only WASI preview 1 and JS interop as its host interfaces. A custom import requires building your own image.
- mruby-based sandboxes (Kobako, Enclave) run a different Ruby dialect from CRuby, so code the LLM writes for CRuby (stdlib, gems) may not run there.

### Gaps
- I did not verify whether ruby.wasm officially supports WASI preview 2 or the component model. The README surfaced only wasip1. I did not measure SecurityBox or Kobako performance. A trendshift claim about Kobako cold-start improvements is unverified.

## Q5. Durable execution: Temporal Ruby SDK

### Takeaway
Temporal's Ruby SDK is GA (since 2025-10-01; 1.13.0 on 2026-12-08). Workflow determinism comes from a **custom deterministic `Fiber::Scheduler`** plus **`TracePoint`-based illegal-call detection**, with documented escape hatches. Temporal publishes AI-agent patterns ("Durable AI" docs and an AI Cookbook). The framework integrations listed in search results are Python/TS agent frameworks; I saw no Ruby-specific agent integration.

### Cited Findings
- "Workflows are backed by a custom, deterministic `Fiber::Scheduler`." "Ruby workflow threads employ a `TracePoint` to catch illegal calls such as `sleep` or `Time.now` or `Thread.new`." The set is configurable through the worker's `illegal_workflow_calls`. "By default, Temporal considers `Logger`, `sleep`, `Timeout.timeout`, `Queue`, etc illegal." The escape hatches are `Temporalio::Workflow::Unsafe.illegal_call_tracing_disabled` and `durable_scheduler_disabled`, plus `Workflow.replaying?`. — [temporalio/sdk-ruby README](https://github.com/temporalio/sdk-ruby)
- Timeline: pre-release at Replay 2025 (March 2025), Public Preview 2025-05-01, GA 2025-10-01. — [Temporal changelog: Ruby SDK GA](https://temporal.io/changelog/ruby-sdk-generally-available), [community announcement](https://community.temporal.io/t/temporals-ruby-sdk-is-now-generally-available/18443), [Public Preview](https://temporal.io/changelog/ruby-sdk-public-preview)
- Temporal published a blog post titled "Temporal Ruby: crash-proof fibers". — [temporal.io blog](https://temporal.io/blog/temporal-ruby-crash-proof-fibers.md)
- Release history on rubygems: 0.1.0 (2023-03-23), 0.2.0 (2024-10-18), 0.4.0 (2025-04-21), 0.5.0 (2025-07-24), 1.0.0 (2025-09-29), latest 1.13.0 (2026-12-08). — [rubygems temporalio](https://rubygems.org/gems/temporalio)
- The README marks some features as experimental: external storage, FIPS and type signatures. — [temporalio/sdk-ruby](https://github.com/temporalio/sdk-ruby)
- "Durable AI" docs: long-running stateful agent loops that "pick up exactly where they left off after a failure". The AI Cookbook covers agentic loops, tool calling, human-in-the-loop with Signals, and a Claude-based loop. Integrations listed: OpenAI Agents SDK, Google ADK, Pydantic AI, Strands, LangGraph, Mastra, Microsoft Agent Framework. — [docs.temporal.io/ai](https://docs.temporal.io/ai), [AI Cookbook](https://docs.temporal.io/ai/cookbook/), [Pydantic AI + Temporal blog](https://temporal.io/blog/build-durable-ai-agents-pydantic-ai-and-temporal.md)

### Inferences
- Temporal's mechanism shows that CRuby can already enforce determinism at the library level, through the `Fiber::Scheduler` hook and `TracePoint`. RAX does not need VM changes for replay-based durability. Replay does not give persistence of live objects; state is rebuilt by re-running the event history.

### Gaps
- The AI docs and integration list come from search snippets; I did not open those pages. I found no Ruby-specific Temporal AI-agent sample, but I did not search exhaustively. I did not open the "crash-proof fibers" blog post.

## Q6. Persistent objects: MagLev

### Takeaway
MagLev was real: a Ruby implementation on GemStone/S, built by GemStone, later GemTalk Systems. It provided transparent, ACID-transactional persistence of a shared object graph across VMs. 1.0 shipped in November 2011, the last listed version is 1.2.0 Alpha 4 (May 2013), and the GitHub repo is archived. Wikipedia lists it among discontinued Ruby implementations. I found no primary source explaining why it died.

### Cited Findings
- MagLev "runs inside an image like Smalltalk, offering transparent object persistence". Persistence is "based on ACID transactions that allow multiple running instances to see a shared object graph". Developer: GemTalk Systems. Initial release 2008. Latest version 1.2.0 Alpha 4, 2013-05-17. Listed under "Discontinued" Ruby implementations. — [Wikipedia: MagLev (software)](https://en.wikipedia.org/wiki/MagLev_(software))
- MagLev 1.0 was released 2011-11; InfoQ wrote that objects are "persisted to disk in the same format they are in shared cache". — [InfoQ: MagLev 1.0](https://www.infoq.com/news/2011/11/ruby-maglev-10)
- Public alpha came in 2009, after a RailsConf 2008 demo. — [InfoQ 2009](https://www.infoq.com/news/2009/11/maglev-public-alpha/), [Slashdot 2008](https://tech.slashdot.org/story/08/05/31/2316215/maglev-ruby-vm-on-gemstone-oodb-wows-railsconf)
- The GitHub repo MagLev/maglev is archived. Its last commit, on 2022-06-17, is a dependabot merge. The README requires 64-bit hardware and root access to raise shared-memory settings, and it depends on GemStone 3.x binaries. — [MagLev/maglev](https://github.com/MagLev/maglev)

### Inferences
- These are plausible causes, not sourced ones: it depended on a proprietary GemStone/S VM and commercial binaries, it needed root for shared memory to install, it was compatible with Ruby 1.8/1.9-era code while CRuby moved on, and its community was small. Any claim in the design doc about "why it died" should be treated as unsourced unless the doc cites something.

### Gaps
- No primary statement from GemTalk or the maintainers about ending MagLev was found. API names such as `Maglev::PERSISTENT_ROOT` and `Maglev.commit_transaction` were not confirmed from a primary source in this pass.
