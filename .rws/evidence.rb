# frozen_string_literal: true

# Evidence: an index of what was measured, kept as Ruby (D-0034). The records stay where they are, as Markdown: the
# entries of docs/design/evidence.md (E1...) and the probes of docs/research/cruby-harness-features.md (X1...) are
# read from those files when asked; the experiments under experiments/ are summed up below, each with its question,
# its answer and the numbers the answer rests on, dated by the run or, where the file does not say, by its commit.
#
#   Evidence.list                    one line each; Evidence.runs, .entries, .probes for one kind
#   Evidence["G5'"], ["E27"], ["X7"] one; .result, .file, .line; Evidence.search(/Codex/) finds by any text
#   Evidence.check                   every id the current docs cite exists, every source file exists, and every number
#                                    quoted below stands in its source
module Evidence
  # An experiment under experiments/, summed up by hand. `numbers` are strings that must stand in `file` as written.
  # `holds` says whether the design that was measured is still rws's.
  Run = Data.define(:id, :date, :file, :question, :answer, :numbers, :holds) do
    def to_s = "#{id} (#{date}#{holds ? '' : ', a design since removed'}): #{answer}"
    def result = answer
    def line = 1
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  # An entry of docs/design/evidence.md. `old` when its header says it measured the old guest design.
  Entry = Data.define(:id, :title, :file, :line, :measured, :result, :used_by, :old) do
    def to_s = "#{id} (#{old ? 'old guest design' : 'evidence.md'}): #{title}"
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  # A probe of docs/research/cruby-harness-features.md, from its table of experiments (Ruby 4.0.10, Linux).
  Probe = Data.define(:id, :what, :scripts, :file, :line) do
    def to_s = "#{id} (cruby-harness-features.md): #{what}"
    def result = "see #{file}, where [measured #{id}] marks each result"
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  RUNS = [
    Run.new("s9", "2026-12-18", "experiments/s9/results.md",
            "Does the subset interpreter beat JSON tool calling on a local model (12 tasks, Qwen 27B)?",
            "11 of 12 against 10 of 12, 5.2% fewer tokens (48,702 against 51,393); without an example reply every " \
            "task failed on the output format (E30)", ["5.2%", "48,702", "51,393"], false),
    Run.new("c8", "2026-12-19", "experiments/c8/results.md",
            "The same tasks with the CRuby guest in place of the subset interpreter",
            "11 of 12 against 10 of 12, 53.8% fewer tokens (23,725 against 51,393); the baseline's failures were " \
            "arithmetic done by the model", ["53.8%", "23,725", "51,393"], false),
    Run.new("c9", "2026-12-19", "experiments/c9/results.md",
            "Does the plugin's ruby tool (MCP) save tokens inside Claude Code, on 11 small tasks?",
            "no: first the tool was not used (6.0% more tokens); presented upfront (D-0022) it was used and cost 12.1% " \
            "more tokens, as each ruby turn replaced a Read or Grep of similar size", ["6.0%", "12.1%"], false),
    Run.new("c10", "2026-12-19", "experiments/c10/results.md",
            "C9's tasks through RAX's own agent loop instead of Claude Code",
            "92.7% fewer tokens and 74.6% lower cost, mostly because the harness's fixed context is small (about 600 " \
            "tokens against 18,000 to 20,000); the own loop was removed later (D-0024)", ["92.7%", "74.6%"], false),
    Run.new("g5p-mcp", "2026-12-19", "experiments/g5p/results.md",
            "G5' through the MCP server: six multi-step tasks, three runs each, in Claude Code and Codex",
            "Claude Code 16.1% fewer tokens; Codex 58.6% more (25.6% more without the skill), as Codex already did " \
            "each task in one shell command", ["16.1%", "58.6%", "25.6%"], false),
    Run.new("G5'", "2026-12-19", "experiments/g5p/results.md",
            "G5' through the shell entry `rax ruby` (D-0026), the same tasks",
            "holds in both: Codex 12.0% fewer tokens, Claude Code 32.4% fewer tokens and 33.3% less cost, with equal " \
            "success (18/18)", ["-12.0%", "-32.4% tokens, -33.3% cost", "18/18"], true),
    Run.new("g5p-code", "2026-12-20", "experiments/g5p/results.md",
            "Does the guest's `Code` (Prism queries) save more on the same tasks?",
            "no gain: 69,661 input tokens a run against 64,732; the tasks were about text more than Ruby's structure",
            ["64,732", "69,661"], true),
Run.new("kb", "2026-12-20", "experiments/kb/results.md",
        "Decisions as Ruby (.rax/decisions.rb) or as Markdown: what an agent spends to answer six questions",
        "the same cost: 0.638 USD for Markdown, 0.650 and, after the API was fixed, 0.654 for Ruby; for finding " \
        "a decision Ruby does not beat Markdown and grep, so the records and the design were not moved then",
        ["0.638", "0.650", "0.654", "Ruby\ndoes not beat Markdown and grep"], true),
    Run.new("long-compaction", "2026-12-20", "experiments/long/results.md",
            "Does an early compaction window, with or without RAX memory, make long work cheaper?",
            "no: 12.41 USD with early compaction and 5.91 with RAX memory, against 2.70 with Claude Code's defaults",
            ["12.41", "5.91", "2.70"], false),
    Run.new("long-calls", "2026-12-21", "experiments/long/results.md",
            "Does `rax setup claude` and its guide cut the model calls of long work (fewer-calls.md 4)?",
            "no difference shown: a mean of 2.62 USD against 2.41; the agent already folds its looks into few commands",
            ["2.62", "2.41"], true),
    Run.new("long-replace", "2026-12-21", "experiments/long/results.md",
            "Can a new session go on from the record's index instead of a compacted context (rax-memory.md 10)?",
            "no: all three runs failed, at 5.01, 5.73 and 6.80 USD, each new session reading the material again",
            ["5.01", "5.73", "6.80"], false),
    Run.new("macos-probe", "2026-12-18", "experiments/macos/RESULTS.md",
            "Does sandbox-exec contain a guest Ruby process on macOS 15 and 26?",
            "33 PASS and 1 FAIL on both: RLIMIT_CPU is not enforced, so CPU needs the host's watchdog; the OS sandbox " \
            "was later replaced by the box (D-0025)", ["33 PASS, 1 FAIL", "RLIMIT_CPU"], false),
    Run.new("linux-probe", "2026-12-18", "experiments/linux/RESULTS.md",
            "Does bubblewrap with seccomp contain a guest Ruby process on Linux?",
            "one FAIL in each run, `mountinfo host paths`: the guest learns host paths and the host name; the OS " \
            "sandbox was later replaced by the box (D-0025)", ["mountinfo host paths"], false),
    Run.new("box-probe", "2026-12-19", "experiments/box-probe/probe-results.md",
            "Is a stock Ruby::Box (4.0.10) a security boundary?",
            "no: `Ruby::Box.main.eval` runs code in the main box, and heap, threads, ENV and the process are shared; " \
            "the patches of box/ close these (box/README.md)", ["Ruby::Box.main.eval", "not a security boundary"], true),
  ].freeze

  EVIDENCE = "docs/design/evidence.md"
  CITE = /\[measured:? ([^\]]+)\]|^\|.*\|\s*((?:[EX]\d+|G5')(?:, (?:[EX]\d+|G5'))*)\s*\|\s*$/

  PROBES = "docs/research/cruby-harness-features.md"

  class << self
    def runs = RUNS
    def entries = parse_entries
    def probes = parse_probes
    def all = runs + entries + probes
    def [](id) = all.find { _1.id == id } || raise(KeyError, "no evidence #{id}")
    def search(pattern) = all.select { |e| e.to_h.values.join(" ").match?(pattern) }

    def list(items = all)
      puts items
      nil
    end

    # Prints what it checked and each problem.
    def check(root = Dir.pwd)
      problems = cited_missing(root) + files_missing(root) + numbers_missing(root)
      puts "checked the citations of the current docs, #{RUNS.size} runs, #{entries.size} entries and " \
           "#{probes.size} probes: #{problems.empty? ? 'no problems' : "#{problems.size} problems"}"
      puts problems
      nil
    end

    private

    def read(root, rel)
      path = File.join(root, rel)
      File.file?(path) ? File.read(path) : ""
    end

    # The ids evidence.md's opening says measured the old guest design, such as "E1-E7, E9".
    def old_ids(text)
      head = text[/\(([^)]*E\d+[^)]*?)\s+measured\s+the\s+old\s+guest\s+design/, 1].to_s
      head.scan(/E(\d+)(?:-E(\d+))?/).flat_map { |a, b| (a.to_i..(b || a).to_i).map { "E#{_1}" } }
    end

    def parse_entries(root = Dir.pwd)
      text = read(root, EVIDENCE)
      old = old_ids(text)
      lines = text.lines
      starts = lines.each_index.select { lines[_1].start_with?("## E") }
      starts.map do |i|
        id, title = lines[i][/\A## (E\d+)\. (.*)/, 1], lines[i][/\A## E\d+\. (.*)/, 1].to_s.strip
        body = lines[(i + 1)...(lines[(i + 1)..].index { _1.start_with?("## ") }.then { _1 ? i + 1 + _1 : lines.size })].join
        field = ->(name) { body[/^- \*\*#{name}\*\*[^:]*: (.*?)(?=^- \*\*|\z)/m, 1].to_s.gsub(/\s+/, " ").strip }
        Entry.new(id:, title:, file: EVIDENCE, line: i + 1, measured: field.("Measured"), result: field.("Result"),
                  used_by: field.("Used by"), old: old.include?(id))
      end
    end

    def parse_probes(root = Dir.pwd)
      read(root, PROBES).lines.each_with_index.filter_map do |l, i|
        m = l.match(/\A\| (X\d+) \| (.*?) \| (.*?) \|\s*\z/) or next
        Probe.new(id: m[1], what: m[2], scripts: m[3], file: PROBES, line: i + 1)
      end
    end

    # Ids of evidence the current docs cite, in [measured: ...] or in the last column of a table, that do not exist.
    def cited_missing(root)
      known = (RUNS.map(&:id) + parse_entries(root).map(&:id) + parse_probes(root).map(&:id))
      docs = defined?(::Design) ? ::Design::CURRENT_DOCS : %w[README.md AGENTS.md docs/design/rws-design.md]
      docs.flat_map do |doc|
        read(root, doc).each_line.with_index(1).flat_map do |line, n|
          line.scan(CITE).flatten.compact.flat_map { _1.scan(/\b[EX]\d+\b|G5'/) }.uniq
              .reject { known.include?(_1) || _1 == "En" || _1 == "Xn" }.map { "#{doc}:#{n} cites #{_1}, which is no evidence" }
        end
      end
    end

    def files_missing(root)
      (RUNS.map(&:file) + [EVIDENCE, PROBES]).uniq.reject { File.file?(File.join(root, _1)) }
                                             .map { "#{_1}: no such file" }
    end

    def numbers_missing(root)
      RUNS.flat_map do |r|
        text = read(root, r.file)
        r.numbers.reject { text.include?(_1) }.map { "#{r.id}: #{_1} does not stand in #{r.file}" }
      end
    end
  end
end
