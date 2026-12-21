# Which turns to hand off, by the context at their start (docs/design/ruby-behind.md 29). For each main-session turn:
# the context at its first call and how many calls it took. A rule hands off every turn whose context is at least a
# limit; each picked turn is priced as in delegate.rb (middle calls in a fresh context of FRESH tokens, an answer of
# ANSWER tokens back) and pays OVERHEAD, so a picked turn of one or two calls only loses. Weights: write 2.0 (the
# one-hour cache), read 0.1, output 5.
#   ruby experiments/transcripts/handoff_rule.rb
require "json"

FRESH = 14_000
ANSWER = 1_000
OVERHEAD = 12_000 # the agent's first call at the one-hour write price, and the main call that starts it
w = ->(u) { u["input_tokens"].to_i + 2.0 * u["cache_creation_input_tokens"].to_i + 0.1 * u["cache_read_input_tokens"].to_i + 5 * u["output_tokens"].to_i }
ctx = ->(u) { u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i }

turns = [] # [context at start, calls, saving if handed off]
total = 0.0
Dir.glob(File.expand_path("~/.claude/projects/**/*.jsonl")).each do |path|
  next if path.include?("/subagents/")

  calls = []
  idx = {}
  turn = seg = 0
  File.foreach(path) do |l|
    j = JSON.parse(l) rescue next
    (seg += 1; next) if j["type"] == "system" && j["subtype"] == "compact_boundary"
    m = j["message"]
    next unless m.is_a?(Hash)
    if j["type"] == "user"
      c = m["content"]
      text = c.is_a?(String) ? c : c.is_a?(Array) && c.none? { _1.is_a?(Hash) && _1["type"] == "tool_result" } ? c.map { _1.is_a?(Hash) ? _1["text"].to_s : "" }.join : nil
      turn += 1 if text && !text.start_with?("<")
    elsif j["type"] == "assistant" && (u = m["usage"])
      idx[m["id"]] ? calls[idx[m["id"]]][0] = u : (idx[m["id"]] = calls.size; calls << [u, turn, seg])
    end
  end
  calls.each { total += w.(_1[0]) }
  groups = calls.each_index.group_by { |i| [calls[i][1], calls[i][2]] }
  groups.each_value do |g|
    big = ctx.(calls[g.first][0])
    s = -OVERHEAD
    if g.size >= 3
      g[1..-2].each do |i|
        u = calls[i][0]
        write = u["cache_creation_input_tokens"].to_i
        grown = ctx.(u) - big
        s += [w.(u) - (0.1 * (FRESH + [grown - write, 0].max) + 2.0 * write + 5 * u["output_tokens"].to_i), 0].max
      end
      left = [ctx.(calls[g.last][0]) - big - ANSWER, 0].max
      later = calls[(g.last + 1)..].to_a.count { _1[2] == calls[g.last][2] }
      s += 0.1 * left * (later + 1)
    end
    turns << [big, g.size, s]
  end
end

printf "%d turns; of 10 calls or more: %d\n", turns.size, turns.count { _2 >= 10 }
[0, 30_000, 60_000, 100_000, 150_000].each do |min|
  picked = turns.select { |b, *| b >= min }
  printf "hand off when the context is %3dk+: %5d turns, saving %+.1f%% of main cost\n", min / 1000, picked.size, 100 * picked.sum { _3 } / total
end
