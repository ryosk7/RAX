# frozen_string_literal: true

# The answer key of part 1: every hunk of the docs, Makefile and code comments that commit b2b4558 corrected, read
# from `git diff -U0 722d9dd b2b4558`, numbered in that order, with its kind. The kinds were fixed before the checks
# were run on the old docs:
#
#   path   the doc names a path of the repository that is wrong, which the paths check reads
#   moved  a fact now kept in .rws/design.rb (frame, record or command), whose table was taken out of the doc
#   prose  anything else: versions and branches, counts, statuses, behaviour, omissions, wording
module Key
  BEFORE = "722d9dd"
  AFTER = "b2b4558"

  KINDS = {
    1 => [:prose, "AGENTS.md says the current work is section 8 (status)"],
    2 => [:prose, "CLAUDE.md names Prism, which is Ruby::Prism in a box (API name)"],
    3 => [:prose, "Makefile says verify runs the escape suite (behaviour)"],
    4 => [:prose, "box/README.md names B1-B5, the suite has B6 (count)"],
    5 => [:prose, "box/README.md misses that master shares Ruby::Prism (omission)"],
    6 => [:prose, "driver.rb cites design 11 T8 for what is T7 (a section that exists, the wrong one)"],
    7 => [:prose, "proposals: box/build-ruby builds rax-box (branch)"],
    8 => [:prose, "proposals: 39 commits, there are 40 (count)"],
    9 => [:prose, "ruby-feature.md status: nothing built yet (status)"],
    10 => [:prose, "ruby-feature.md: the rax-box patches (branch)"],
    11 => [:prose, "ruby-feature.md: 28 commits on v4.0.10 (count, branch)"],
    12 => [:prose, "ruby-feature.md: commit 13b198a is not on rws-master (commit id)"],
    13 => [:prose, "ruby-feature.md: proposals exist only as one branch (status)"],
    14 => [:path, "ruby-feature.md: core/lib/rws/observation.rb, now in agents/ (and the name is open)"],
    15 => [:path, "ruby-feature.md: core/lib/rws/http_transport.rb and sse.rb, removed (and rws run)"],
    16 => [:prose, "ruby-feature.md: make verify runs the escape suite (behaviour)"],
    17 => [:prose, "rws-design.md: CRuby 4.0.10 (version)"],
    18 => [:prose, "rws-design.md: D-0008 listed as binding, it is replaced (decision)"],
    19 => [:prose, "rws-design.md: `rws run` for what was `rax run` (name)"],
    20 => [:prose, "rws-design.md: D-0029, D-0030, D-0033 missing (omission)"],
    21 => [:prose, "rws-design.md: the hook also lists .rws files (omission)"],
    22 => [:path, "rws-design.md goals: test/plugin/host_test.rb, test/guest/session_test.rb (and 4.0.10, loading)"],
    23 => [:prose, "rws-design.md glossary: no Result, observation made by layer 3 (omission)"],
    24 => [:prose, "rws-design.md: the hook reads index.json only (behaviour)"],
    25 => [:prose, "rws-design.md: host on 4.0.10 with rax-box (version, branch)"],
    26 => [:prose, "rws-design.md: .so only from the standard library (behaviour)"],
    27 => [:prose, "rws-design.md: the two layers not described (omission)"],
    28 => [:prose, "rws-design.md: LLM code can patch the driver, which is frozen (behaviour)"],
    29 => [:prose, "rws-design.md: returns the observation, it returns a Result (wording)"],
    30 => [:prose, "rws-design.md: says so in the observation (wording)"],
    31 => [:path, "rws-design.md: test/guest/session_test.rb (moved to test/agents)"],
    32 => [:prose, "rws-design.md: Regexp.timeout set at boot, it is not (behaviour)"],
    33 => [:prose, "rws-design.md: reads leave out Gem.path (behaviour)"],
    34 => [:prose, "rws-design.md: require only from stdlib and .rws (behaviour)"],
    35 => [:prose, "rws-design.md: code.rb not named at boot (omission)"],
    36 => [:prose, "rws-design.md: IO#write captured, it is IO#flush (API name)"],
    37 => [:prose, "rws-design.md: box/image required, Regexp.timeout set (behaviour)"],
    38 => [:prose, "rws-design.md: boot replies version and platform only (behaviour)"],
    39 => [:moved, "rws-design.md frames: boot and run fields"],
    40 => [:moved, "rws-design.md frames: load fields"],
    41 => [:moved, "rws-design.md frames: restore fields"],
    42 => [:prose, "rws-design.md: changed values listed under assigned (behaviour)"],
    43 => [:prose, "rws-design.md: `not kept`, printed as `not kept across restarts` (output text)"],
    44 => [:prose, "rws-design.md: who makes the observation (omission)"],
    45 => [:prose, "rws-design.md store: hook.log missing (omission)"],
    46 => [:moved, "rws-design.md records: rax_version"],
    47 => [:moved, "rws-design.md records: turn_edits fields"],
    48 => [:moved, "rws-design.md records: tail_truncated missing"],
    49 => [:prose, "rws-design.md: restored in the background at host start (behaviour)"],
    50 => [:prose, "rws-design.md: an ephemeral session works (behaviour)"],
    51 => [:prose, "rws-design.md: print the observation (wording)"],
    52 => [:prose, "rws-design.md commands: the hook's reads, setup's layer (behaviour)"],
    53 => [:moved, "rws-design.md commands: --handoff and hook user-prompt-submit missing"],
    54 => [:moved, "rws-design.md commands: version missing"],
    55 => [:prose, "rws-design.md T7: patches the driver (behaviour)"],
    56 => [:prose, "rws-design.md: pinned to 4.0.10 by D-0008, rax-box (version, decision)"],
    57 => [:path, "rws-design.md tests: test/plugin/codex_shell_test.rb (and an idle-exit test that does not exist)"],
  }.freeze
end
