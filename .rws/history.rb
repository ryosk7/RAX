# frozen_string_literal: true

# History: what was tried (each dated by the commit that recorded it) for rws (named RAX then) and stopped, kept as Ruby (D-0034), so that an idea is not tried
# again without knowing how it went. Each attempt says what it was, how it was tested, what came out, and the lesson;
# the record it rests on stays in Markdown (`source`, at the heading `at`, the whole line), with the run in Evidence where there is one.
#
#   History.list                  one line each; History["map"]; History.search(/hook/)
#   History.lessons               the lessons alone, the shortest way to what not to try again
#   History.check                 every source and heading exists, every quoted number stands in its source, every
#                                 Evidence run and decision named exists
module History
  # `status`: removed (built and taken out), rejected (decided against), stopped (tested, not built on), kept
  # (tested and kept), open (not decided). `numbers` are strings that must stand in `source` as written.
  Attempt = Data.define(:id, :date, :status, :idea, :result, :lesson, :source, :at, :numbers, :evidence, :decisions) do
    def to_s = "#{id} (#{date}, #{status}): #{idea}"
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  BEHIND = "docs/design/ruby-behind.md"
  MEMORY = "docs/design/rax-memory.md"

  ATTEMPTS = [
    Attempt.new("subset-interpreter", "2026-12-18", "rejected",
                "Run the LLM's code in a Ruby subset interpreted by the host, not in CRuby",
                "11 of 12 tasks with 5.2% fewer tokens than JSON tool calling on a local model; missing methods " \
                "such as sort_by! failed turns",
                "Without CRuby it is not Ruby: an LLM writes the whole language and expects its library",
                "experiments/s9/results.md", "# S9 results", ["5.2%"], ["s9"], ["D-0011"]),
    Attempt.new("os-sandbox-guest", "2026-12-18", "removed",
                "Run the guest as a separate Ruby process under an OS sandbox (bubblewrap and seccomp on Linux, " \
                "sandbox-exec on macOS)",
                "Linux leaked host paths through mountinfo; macOS did not enforce RLIMIT_CPU; two OS layers to keep",
                "Make Ruby::Box the boundary and patch CRuby where it is not one, instead of a layer under Ruby",
                "experiments/macos/RESULTS.md", "## Summary", ["RLIMIT_CPU"], ["macos-probe", "linux-probe"],
                ["D-0025"]),
    Attempt.new("own-agent-loop", "2026-12-19", "removed",
                "RAX as its own agent harness (`rax run`), driving the model over the Ruby session",
                "92.7% fewer tokens than Claude Code on the same tasks, mostly because its fixed context was small",
                "People keep the agents they use; a saving from replacing the harness is not one rws can give inside it",
                "experiments/c10/results.md", "## What the comparison measures", ["92.7%"], ["c10"], ["D-0024"]),
    Attempt.new("mcp-plugin", "2026-12-19", "removed",
                "Reach the session through an MCP tool and a plugin in Claude Code and Codex",
                "Claude Code 16.1% fewer tokens on multi-step tasks but more on small ones; Codex 58.6% more, as it " \
                "found and read the skill before each first call",
                "An entry the agent already has (its shell) costs no extra turns; the shell entry `rws ruby` won in both",
                "experiments/g5p/results.md", "## Codex: G5' does not hold", ["58.6%"], ["c9", "g5p-mcp", "G5'"],
                ["D-0026", "D-0027"]),
    Attempt.new("early-compaction", "2026-12-20", "removed",
                "Compact the context early (a 100k window) and keep the work in RAX's memory instead",
                "Every arm succeeded, but early compaction cost 2.2 to 4.6 times the default arm; RAX memory halved " \
                "the damage, not more",
                "Each compaction is a call at full size and the agent reads again what it lost; do not make the " \
                "context drop more often",
                MEMORY, "# RAX memory: the session in place of the context", ["2.2 to 4.6 times"], ["long-compaction"], []),
    Attempt.new("session-replace", "2026-12-21", "removed",
                "End the session every 8 turns and go on in a fresh one from the record's index, never compacting",
                "All three runs failed, after the ten sessions allowed, each new session reading the material again",
                "An index is not the context: a fresh session pays to rebuild what it needs",
                MEMORY, "## 10. The context replaced, not compacted", [], ["long-replace"], []),
    Attempt.new("fewer-calls-guide", "2026-12-21", "stopped",
                "Cut model calls on long work with `rax setup claude` and its guide",
                "No difference shown; the agent called `rax ruby` 0 to 2 times a run",
                "The agent already folds its looks into a few shell commands; the calls rws could save are not made",
                "docs/design/fewer-calls.md", "# Fewer model calls: what RAX adds to cut the cost of agent work", [], ["long-calls"], []),
    Attempt.new("traced-rerun", "2026-12-21", "removed",
                "After a failing test, rerun it with TracePoint and put the last calls and the raise beside the output",
                "The free check before any paid run failed: the suspects pointed the wrong way in ten tasks of twelve",
                "A fact that points the wrong way only adds tokens; check for free before a paid run",
                BEHIND, "## 5. The free check before the paired runs, and the result", ["ten tasks of twelve"], [], []),
    Attempt.new("session-map", "2026-12-21", "removed",
                "Give the agent, at session start, a map of the project's Ruby from Prism (signatures with line ranges)",
                "P cost less in 4 of 11 pairs, median ratio 1.07; 2.30 USD against 2.22",
                "Context added at the start is read again by every later call; it pays only where the agent wanders",
                BEHIND, "## 6. Less reading and searching: the map at session start", ["median ratio P/A of 1.07"],
                [], []),
    Attempt.new("late-map", "2026-12-21", "stopped",
                "Give the same map later, at the agent's third read or search",
                "On twelve new tasks it cost less in 1 of the 5 where it was given, median ratio 1.06",
                "A first look on few tasks passed only by noise; test on new tasks before building on it",
                BEHIND, "## 8. The late map on new tasks, all at once", ["median ratio 1.06"], [], []),
    Attempt.new("forced-ruby", "2026-12-21", "stopped",
                "Make the agent work in Ruby for every step",
                "F cost more: 2 of 12 lower, total +18%, 97 model calls against 66",
                "Forcing Ruby on steps the shell does as well adds calls and output",
                BEHIND, "## 10. Ruby made the way, and the reading half alone", ["(+18%)"], [], []),
    Attempt.new("reading-instruction", "2026-12-21", "kept",
                "Tell the agent to read only what it needs (the guide's last paragraph)",
                "N cost less in 9 of 12, median 0.85; later any CLAUDE.md was found to make runs cheaper, so part of it " \
                "is the file's presence",
                "Compare with a CLAUDE.md in both arms; a prompt's length alone moves the cost",
                BEHIND, "## 15. A CLAUDE.md of any kind makes a run cheaper", ["A CLAUDE.md of any kind"], [], []),
    Attempt.new("fold-steps", "2026-12-21", "stopped",
                "Ask the agent to run steps together, in the shell or in Ruby, on short and long sessions",
                "About 2% to 3% saved, the size of the difference between two batches of the same arm",
                "Claude Code already folds what can be folded; a median within about ten percent of 1 shows nothing",
                BEHIND, "## 17. Does running the steps together pay, before building a way to do it in Ruby",
                ["total -3%"], [], []),
    Attempt.new("result-stash-hook", "2026-12-21", "stopped",
                "A PostToolUse hook keeps large tool results in Ruby and shows the model a short form",
                "H cost more on review tasks (median 1.07 in dollars); the agent then read ranges in more calls",
                "Hiding what the model asked for makes it ask again",
                BEHIND, "## 25. Review tasks, where the agent reads files whole", ["H lower in 5 of 18, median 1.07"],
                [], []),
    Attempt.new("delegate", "2026-12-21", "stopped",
                "Move the middle of a turn into a subagent's fresh context",
                "D lower in 0 of 18 pairs in dollars, median 1.99",
                "A subagent's first call pays for its own context; halving the main calls is not halving the cost",
                BEHIND, "## 27. The middle of a turn in a fresh context", ["D lower in 0 of 18, median 1.99"], [], []),
    Attempt.new("handoff", "2026-12-21", "open",
                "At 100k tokens and over, Ruby's UserPromptSubmit hook asks for the turn in a subagent (`--handoff`)",
                "Cheaper in tokens, not in money: R lower in 0 of 8, median 1.22; only a Haiku subagent saved " \
                "money (Q lower in 7 of 8, median 0.46)",
                "Judge in dollars at the real prices, not in weighted tokens; whether to keep D-0028 is open",
                BEHIND, "## 33. The measure fixed, and every session experiment judged again in dollars",
                ["R lower in 0 of 8, median 1.22", "Q lower in 7 of 8, median 0.46"], [], ["D-0028"]),
Attempt.new("knowledge-as-ruby-lookup", "2026-12-20", "kept",
            "Keep the decisions as Ruby (.rax/decisions.rb) instead of Markdown, for an agent to look them up",
            "Six questions cost the same as with Markdown (0.654 USD against 0.638); the agent used the API " \
            "but spent what it saved on a second call to check",
            "Kept for the rules Decisions.check runs, not for lookup cost; Ruby does not make finding a fact " \
            "cheaper than grep",
            "experiments/kb/results.md", "## What the agent ran in Ruby, and a second try", ["0.654"], ["kb"],
            ["D-0034"]),
    Attempt.new("code-queries", "2026-12-20", "kept",
                "`Code` in the box answers definitions, calls, constants and comments from Prism in one call",
                "No gain on the G5' tasks (69,661 input tokens a run against 64,732), which were about text",
                "Kept for tasks about Ruby's structure; not shown to save on tasks about text",
                "experiments/g5p/results.md", "## The guest's Code queries (Prism), one run each", ["69,661"],
                ["g5p-code"], []),
    Attempt.new("brief-out-of-context", "2026-12-24", "stopped",
                "Take blocks of AGENTS.md and CLAUDE.md out of the context every call reads, to be looked up in .rws",
                "Over 106 local transcripts no block pays to move (one lookup costs more than keeping it), and the " \
                "most any change could save is 3.95 USD of 532.53, under the spread between runs",
                "The briefs are not where the money goes; what every call reads again is what the session adds",
                "experiments/context/results.md",
                "# Taking AGENTS.md and CLAUDE.md out of the context: what it could save", ["3.95"], [], []),
  ].freeze

  class << self
    def all = ATTEMPTS
    def [](id) = ATTEMPTS.find { _1.id == id } || raise(KeyError, "no attempt #{id}")
    def search(pattern) = ATTEMPTS.select { |a| a.to_h.values.flatten.join(" ").match?(pattern) }

    def list(attempts = ATTEMPTS)
      puts attempts
      nil
    end

    def lessons
      ATTEMPTS.each { puts "#{_1.id}: #{_1.lesson}" }
      nil
    end

    # Prints what it checked and each problem.
    def check(root = Dir.pwd)
      problems = ATTEMPTS.flat_map { problems_of(_1, root) }
      problems += ATTEMPTS.map(&:id).tally.select { _2 > 1 }.keys.map { "#{_1}: two attempts with this id" }
      puts "checked #{ATTEMPTS.size} attempts: #{problems.empty? ? 'no problems' : "#{problems.size} problems"}"
      puts problems
      nil
    end

    private

    def problems_of(a, root)
      path = File.join(root, a.source)
      return ["#{a.id}: #{a.source} does not exist"] unless File.file?(path)

      text = File.read(path)
      list = []
      list << "#{a.id}: no heading #{a.at.inspect} in #{a.source}" unless text.each_line.any? { _1.chomp == a.at }
      list += a.numbers.reject { text.include?(_1) }.map { "#{a.id}: #{_1.inspect} does not stand in #{a.source}" }
      if defined?(::Evidence)
        known = ::Evidence::RUNS.map(&:id)
        list += a.evidence.reject { known.include?(_1) }.map { "#{a.id}: no Evidence run #{_1}" }
      end
      if defined?(::Decisions)
        known = ::Decisions.all.map(&:id)
        list += a.decisions.reject { known.include?(_1) }.map { "#{a.id}: no decision #{_1}" }
      end
      list
    end
  end
end
