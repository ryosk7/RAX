# What running a turn's middle calls in a fresh context could save (docs/design/ruby-behind.md 27). A turn is the calls
# between two prompts of the person, in the main session (not an agent's). If its calls 2..n-1 ran instead in a fresh
# context that starts at FRESH tokens (an agent's own prompt, cached) and grows as the turn did, and only an answer of
# ANSWER tokens came back, the turn's first and last calls stay in the big context, the middle calls read the small
# one, and the main context grows by the answer instead of by everything the middle calls added. The later calls of
# the session read that difference again (0.1 each). Bound: no call is added or saved, and the work is the same.
# Each handed-off turn also pays OVERHEAD for starting the agent (its first call: 7,928 weighted on average in the
# forks of section 27), and only turns of MIN calls or more are handed off.
#   ruby experiments/transcripts/delegate.rb [FRESH] [ANSWER] [OVERHEAD] [MIN]
require "json"

FRESH = Integer(ARGV[0] || 20_000)
ANSWER = Integer(ARGV[1] || 1_000)
OVERHEAD = Integer(ARGV[2] || 0)
MIN = Integer(ARGV[3] || 3)
total = saved = 0.0
turns = Hash.new(0)
w = ->(u) { u["input_tokens"].to_i + 1.25 * u["cache_creation_input_tokens"].to_i + 0.1 * u["cache_read_input_tokens"].to_i + 5 * u["output_tokens"].to_i }
ctx = ->(u) { u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i }

Dir.glob(File.expand_path("~/.claude/projects/**/*.jsonl")).each do |path|
  next if path.include?("/subagents/")

  calls = [] # [usage, turn, segment]
  idx = {}
  turn = seg = 0
  File.foreach(path) do |l|
    j = JSON.parse(l) rescue next
    (seg += 1; next) if j["type"] == "system" && j["subtype"] == "compact_boundary"
    m = j["message"]
    next unless m.is_a?(Hash)
    if j["type"] == "user"
      c = m["content"]
      prompt = c.is_a?(String) ? !c.start_with?("<") : c.is_a?(Array) && c.none? { _1.is_a?(Hash) && _1["type"] == "tool_result" }
      turn += 1 if prompt
    elsif j["type"] == "assistant" && (u = m["usage"])
      idx[m["id"]] ? calls[idx[m["id"]]][0] = u : (idx[m["id"]] = calls.size; calls << [u, turn, seg])
    end
  end
  # Which calls are a turn's middle ones, and what each turn's end leaves out of the main context.
  middle = {}
  leaves = {}
  calls.each_index.group_by { |i| [calls[i][1], calls[i][2]] }.each_value do |g|
    turns[[g.size, 10].min] += 1
    next if g.size < [MIN, 3].max

    saved -= OVERHEAD

    g[1..-2].each { middle[_1] = g.first }
    leaves[g.last] = [ctx.(calls[g.last][0]) - ctx.(calls[g.first][0]) - ANSWER, 0].max
  end
  less = 0 # tokens the main context holds less than it did, since the last compaction
  seg = nil
  calls.each_with_index do |(u, _, s), i|
    total += w.(u)
    less = 0 if s != seg
    seg = s
    if middle[i]
      grown = ctx.(u) - ctx.(calls[middle[i]][0])
      write = u["cache_creation_input_tokens"].to_i
      fresh = 0.1 * (FRESH + [grown - write, 0].max) + 1.25 * write + 5 * u["output_tokens"].to_i
      saved += [w.(u) - fresh, 0].max
    else
      saved += 0.1 * [less, u["cache_read_input_tokens"].to_i].min
    end
    less += leaves[i] if leaves[i]
  end
end
printf "main-session turns by calls: %s\n", turns.sort.map { |n, c| "#{n == 10 ? '10+' : n}:#{c}" }.join(" ")
printf "bound of the saving (fresh %d, answer %d, overhead %d, turns of %d calls or more): %.1f%% of the main sessions' weighted cost\n",
       FRESH, ANSWER, OVERHEAD, MIN, 100 * saved / total
