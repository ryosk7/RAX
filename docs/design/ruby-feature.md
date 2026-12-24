# rws as a feature of Ruby (D-0029)

Status: agreed with the person on 2026-12-23. The order of work (section 8) is done and the open questions (section
7) are decided, on 2026-12-24; what else is built says so.

## 1. The intent

The person, 2026-12-23: "irb is only one example. I want it positioned as a feature taken into Ruby. The intent is
to build it so it can be merged into Ruby later, and easily." D-0023 already said rws is meant to become part of Ruby
one day, as irb did. D-0029 makes that the rule for how rws is cut: what could go into Ruby is built as Ruby builds
things, and what only an agent needs stays outside it.

This is not about copying irb's commands. irb is the example of a tool that started outside Ruby and now ships with
it as a bundled gem, with no dependency, in Ruby's own style.

## 2. Three layers

| Layer | What it is | Where it goes | Judged by |
|---|---|---|---|
| 1. CRuby | the `rws-master` patches: restricted `Ruby::Box`, `ObjectSpace.watch_writes`, `Ruby::Box::Image`, small fixes | ruby/ruby, as separate proposals | natural as Ruby, its own tests |
| 2. A gem shipped with Ruby | a project's persistent session and what it needs | a bundled gem (D-0031) | natural as Ruby |
| 3. Outside Ruby | what each agent needs, and the experiments | this repository, outside the gem | cost and tokens, measured |

Rules:

- Layer 2 uses layer 1 and the standard library only. It never names an agent, never reads an agent's files and
  never formats text for a model. It answers with Ruby values; a command over it prints them.
- Layer 3 uses layer 2 through its public API. Layer 2 never requires anything from layer 3.
- Layer 1 and 2 are not shaped by token counts. Whether something saves an agent money is a layer 3 question, and is
  measured there (ruby-behind.md 33 has the method).
- Code no layer uses is removed.

## 3. Layer 1: CRuby

The branch `rws-master` holds 40 commits on master 525c78703b (70 files, about 4,500 lines added), PR 19605 and
PR 18707 by others included. docs/design/ruby-core-proposals.md already
splits them into proposals in the order to send them: the plain bug fixes first (Marshal in boxes, Kernel output,
`TOPLEVEL_BINDING`, Ractor and boxes, module names), then `ObjectSpace.watch_writes`, the restricted box, and what a
session image needs. Two things to add to that file:

- `30f181153b` (`13b198a` on rax-box): a restricted box may load `etc` (the user, group and `uname` functions raise SecurityError), and a box
  running in a ractor it did not make has its own default random generator, so `srand` is no longer refused.
- Each proposal must apply and pass `make test-all` on its own, on top of only the proposals before it. Four are
  separate branches on the fork already (section 8, step 4a); the rest exist only inside `rws-master`, and cutting them
  out is the work of this layer.

Sending any proposal to ruby-core still needs the person's OK.

## 4. Layer 2: the gem

What belongs here, from today's files:

| File | Role | Note |
|---|---|---|
| core/lib/rws/session.rb | a project's session: guest, record, turns | the centre of the gem's API; `run` returns a Result |
| core/lib/rws/result.rb | what a turn gives back, as data | |
| core/lib/rws/guest.rb, core/guest/driver.rb | the restricted box and the code that runs in it | |
| core/guest/code.rb | the project's Ruby as Prism sees it | |
| core/lib/rws/host.rb, client.rb | one process per project, reached over a Unix socket | |
| core/lib/rws/store.rb, blob_store.rb, journal.rb, canonical_json.rb | the session's record | |
| core/lib/rws/edits.rb | the box's writes and undo | |
| core/lib/rws/limits.rb | budgets of a guest | |
| core/lib/rws/analysis.rb | syntax check and caret of an error, with Prism | |
| core/lib/rws/ruby_install.rb | the CRuby the guest runs | |
| core/lib/rws/doctor.rb | checks the requirements | |
| core/lib/rws/terminal.rb | makes text from the guest safe for a terminal | |
| core/lib/rws/cli.rb | the command | `ruby`, `undo`, `reset`, `stop`, `host`, `doctor`, `version`; it names no agent |
| core/exe/rws | the gem's executable | runs cli.rb with Ruby::Box on, on the Ruby that runs it |

What has to change for it to be natural as Ruby:

- **A Ruby API first.** Today the way in is the command `rws ruby`, and the session's answer is the text the command
  prints. The gem should be usable from Ruby (open a project's session, evaluate code in it, read the value back,
  undo), with the command as a thin layer over that API.
- **Answers are values.** Done for turns (section 8, step 3): `Session#run` returns a `RWS::Result`, and the report
  for a model (`turn N ok in X ms`, `defined:`, `assigned:`, `not kept across restarts:`) is made in layer 3, by
  agents/lib/rws/agent/observation.rb. Undo and reset still answer with a message.
- **Conventions of gems shipped with Ruby.** No dependency outside Ruby; tests that `rake test` runs, as Ruby's CI runs a bundled gem's (D-0031);
  documentation in RDoc. The name is `rws` (D-0033).

## 5. Layer 3: outside Ruby

| File | Role |
|---|---|
| agents/lib/rws/extension.rb, agent/commands.rb | the extension of the rws command: `setup`, `hook`, `rws ruby`'s report for a model, and where this checkout's box Ruby comes from |
| agents/lib/rws/agent/setup.rb | `rws setup claude|codex`: settings, rule and instructions for an agent |
| agents/lib/rws/agent/hook.rb, knowledge.rb | the SessionStart hook and what it says about `.rws/` |
| agents/lib/rws/agent/handoff.rb | the hand-off hook (D-0028) |
| agents/lib/rws/agent/observation.rb | the report printed for a model, made from a Result |
| experiments/ | every measurement |

The entry an agent uses stays the shell command for now (D-0027). Whether Claude Code should reach layer 2 another
way is a layer 3 question, decided by measurement and by the person.

## 6. Removed: code no layer uses

Removed in `20b0236`: `core/lib/rax/http_transport.rb` and `core/lib/rax/sse.rb`, with their tests, the last of RAX's
own model clients; `rax run` and the clients had gone in `a4f21a9`.

## 7. Open questions

1. **The name.** Decided (D-0033): layer 2 is `rws`, Ruby Workspace, the place where an LLM thinks and works in
   Ruby. irb's `IRB::WorkSpace` is the binding code is evaluated in; this one is a project's, and it lasts and is
   contained. Everything is named so: layer 3 is the extension of the same `rws` command, and the CRuby branch is
   `rws-master`; nothing reads the earlier rax names.
2. **Default gem or bundled gem.** Decided (D-0031): a bundled gem. Ruby is moving gems from default to bundled
   (irb, reline, rdoc and logger by 4.0, prism on master), and a default gem is for what Ruby or RubyGems needs to
   start. A bundled gem is first an ordinary gem; the session depends on layer 1 being in Ruby, so it can only be
   proposed after layer 1.
3. **Tests.** Decided with question 2 (D-0031): minitest, as today. Ruby's CI runs a bundled gem's own tests with
   `rake test` in its directory (`make test-bundled-gems`), so the gem gets a Rakefile whose `test` task runs the
   tests `rake test` runs here.
4. **Where layer 3 lives.** Decided (D-0032): in this repository, with layer 2, until the gem is proposed. Before
   that, layer 2 moves to a repository of its own, which Ruby's CI would clone and the ruby organization would
   likely take over; agents/, experiments/ and box/ stay here, and layer 3 later ships as a gem of its own that
   uses layer 2. Until then layer 2 is kept ready to move: it has its own command (core/exe/rws), its tests
   (test/core, test/guest, test/containment) run it through that command, and test/core/layers_test.rb checks
   that neither the code nor those tests reach agents/ or bin/rws.

## 8. Order of work

1. Remove the unused code (section 6). Done (`20b0236`), and the recorded streams of the local model
   (test/fixtures/openai_compatible) with step 2.
2. Move `setup` and `hook` out of the gem's command and files into a layer 3 directory; layer 2 must not require them.
   Done: agents/lib/rws/agent/ holds them, and agents/lib/rws/extension.rb adds them to the rws command, which loads
   an installed rws/extension.rb as RubyGems loads its plugins (D-0033). Tests of layer 3 are under test/agents/, and
   test/core/layers_test.rb checks that nothing under core/ requires a file of agents/lib/rws/ or names an agent. Every command and its output are as before.
3. Give the session a Ruby API that returns values; make `rws ruby` and observation.rb use it from layer 3.
   Done for turns: `Session#run` returns a `RWS::Result` (status, value, error with its caret, output, changes,
   losses, warnings, times, and the session's notes as `Result::Note` kinds with their details), the host sends it as
   JSON and `Client#run` gives the same Result back. observation.rb moved to agents/ and renders a Result as before;
   bin/rws prints that, byte for byte the text it printed before. The session's own command prints what Ruby would:
   the output, then `=> value`, or the exception and its frames on stderr. test/guest/session_result_test.rb checks
   the data; test/agents/session_test.rb keeps every earlier assertion on the text, through the renderer. Undo and
   reset still answer with a message (`Session::Reply`); they become data when their callers need more than it.
4. Move the patches to ruby master (D-0030) and cut them into the proposals of ruby-core-proposals.md.
   a. Checked on master 525c78703b: proposals 1 (Marshal) and 2 (output) are fixed there, and of proposal 4 only
      the crash is; master keeps the standard streams per ractor on purpose (Bug #21867). Left: the ISeq caches,
      the main object and `TOPLEVEL_BINDING`, module names, `ObjectSpace.watch_writes`, and proposal 4's require
      in a Ractor, which still loads into the main box (Bug #22750). Proposal 4 and the ISeq caches are ported
      (branches `box-ractor-require` and `box-iseq-cache`, see ruby-core-proposals.md), and so is the `load_iseq`
      hook of the loading box (`box-load-iseq-hook`), a stopgap until Bug #21339 is fixed on master, and
      `ObjectSpace.watch_writes` with YJIT and ZJIT (`objspace-watch-writes`); the main object and module names wait
      for PR 18707.
   b. For each left: search master's history and bugs.ruby-lang.org first; port only what is still open, as its
      own branch on master with its tests, passing `make test-all` alone.
   c. Redesign the restricted box (P6) and the box image (P7) on master, with the restricted box's own standard
      streams; keep rws's `make verify` and the containment suite passing on the result.
      Done on branch `rws-master` (ruby-core-proposals.md): btest, test-all and the containment suite pass on it;
      rws's tests fail only where step 4d changes rws.
   d. Move bin/rws, doctor, box/build-ruby and `.ruby-version` to the master branch in one change.
      Done: `.ruby-version` is 4.1.0, master's version; box/build-ruby builds `rws-master`; rws uses `Ruby::Prism`
      and json 3; `rake test` passes `RWS_RUBY` to the bin/rws its tests run, and `rake box_escapes` runs the escape
      suite's host side on the box Ruby. CI builds with a released base Ruby, as master has no release.
5. Settle the open questions with the person.

Each step kept the tests passing (`make verify` then, `rake test` now) and changes no behaviour an agent sees, except where the step says so.
