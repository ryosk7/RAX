# What removing old tool results could save, if done only where the cache is cold anyway (docs/design/ruby-behind.md
# 20). A call is cold when it writes at least half of its context to the cache (the cache expired, or the session
# was resumed): its whole prefix is written at 1.25 whatever it holds, so a prefix without the old tool results costs
# no extra write there. At a cold call, the old results are those returned before the last prompt of the person
# (earlier turns), since the last compaction; their tokens are estimated from their characters, by the session's own
# ratio of context tokens to transcript characters. The upper bound of the saving: 1.25 x removed at the cold call,
# and 0.1 x removed at every later call up to the next cold call. Nothing is charged for results the agent would
# then have to fetch again; for that, the share of reads of a file already read in an earlier turn is given.
# Then cuts anywhere: the best single cut a segment between cold calls, knowing the future (a bound for any rule),
# and rules that do not know the future: cut when the old results reach N tokens and a share S of the context.
#   ruby experiments/transcripts/prune.rb
require "json"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))

def chars(c) = c.is_a?(Array) ? c.sum { _1.is_a?(Hash) ? _1["text"].to_s.size : 0 } : c.to_s.size
def weigh(u) = u["input_tokens"].to_i + 1.25 * u["cache_creation_input_tokens"].to_i + 0.1 * u["cache_read_input_tokens"].to_i + 5 * u["output_tokens"].to_i
def context(u) = u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i

total = saved = oracle = 0.0
cold_n = calls_n = 0
reads = rereads = 0
removed_at_cold = []
RULES = [10_000, 30_000, 60_000].product([0.3, 0.5]).to_h { [_1, 0.0] }

Dir.glob(File.join(ROOT, "**", "*.jsonl")).each do |path|
  seen = {}
  calls = [] # [usage, old result chars, all chars] in order, one per message id
  old = cur = all = 0 # result chars before the last prompt, since it; all content chars since the compaction
  read_turn = {}
  turn = 0
  File.foreach(path) do |line|
    j = JSON.parse(line) rescue next
    if j["type"] == "system" && j["subtype"] == "compact_boundary"
      old = cur = all = 0
      read_turn.clear
      next
    end
    m = j["message"]
    next unless m.is_a?(Hash)
    if j["type"] == "user"
      c = m["content"]
      if c.is_a?(String) || (c.is_a?(Array) && c.none? { _1.is_a?(Hash) && _1["type"] == "tool_result" })
        old += cur
        cur = 0
        turn += 1
        all += chars(c)
      else
        n = c.sum { _1.is_a?(Hash) && _1["type"] == "tool_result" ? chars(_1["content"]) : 0 }
        cur += n
        all += n
      end
    elsif j["type"] == "assistant"
      Array(m["content"]).each do |b|
        next unless b.is_a?(Hash)
        all += b["text"].to_s.size + b["thinking"].to_s.size + (b["input"] ? JSON.generate(b["input"]).size : 0)
        next unless b["type"] == "tool_use" && b["name"] == "Read"
        f = b.dig("input", "file_path")
        reads += 1
        rereads += 1 if read_turn[f] && read_turn[f] < turn
        read_turn[f] ||= turn
      end
      u = m["usage"] or next
      if (k = seen[m["id"]])
        calls[k][0] = u
      else
        seen[m["id"]] = calls.size
        calls << [u, old, all]
      end
    end
  end
  first = calls.first && context(calls.first[0])
  # The best single cut a segment (between cold calls) could make, knowing the future: at call k, remove the old
  # results R_k; the call writes its whole prefix (1.25 x (context - R)) instead of reading it (0.1 x what it read),
  # and every later call of the segment reads R_k less.
  segments = calls.slice_before { |u, *| context(u) > 0 && u["cache_creation_input_tokens"].to_i >= context(u) / 2 }
  segments.each do |seg|
    RULES.each_key do |rule|
      n, share = rule
      seg.each_with_index do |(u, o, a), k|
        ctx = context(u)
        next if k.zero? || ctx <= first || a.zero?
        r = [o * (ctx - first).to_f / a, ctx - first].min
        next unless r >= n && r >= share * ctx
        RULES[rule] += 0.1 * r * (seg.size - k - 1) - (1.25 * (ctx - r) - (1.25 * u["cache_creation_input_tokens"].to_i + 0.1 * u["cache_read_input_tokens"].to_i))
        break
      end
    end
  end
  segments.each do |seg|
    best = 0.0
    seg.each_with_index do |(u, o, a), k|
      ctx = context(u)
      next if k.zero? || ctx <= first || a.zero?
      r = [o * (ctx - first).to_f / a, ctx - first].min
      gain = 0.1 * r * (seg.size - k - 1) - (1.25 * (ctx - r) - (1.25 * u["cache_creation_input_tokens"].to_i + 0.1 * u["cache_read_input_tokens"].to_i))
      best = gain if gain > best
    end
    oracle += best
  end
  removed = 0.0
  calls.each do |u, o, a|
    w = weigh(u)
    total += w
    calls_n += 1
    ctx = context(u)
    if u["cache_creation_input_tokens"].to_i >= ctx / 2 && ctx > 0
      cold_n += 1
      per_char = a > 0 && ctx > first ? (ctx - first).to_f / a : 0
      removed = [o * per_char, ctx - first].min
      removed_at_cold << removed
      saved += 1.25 * removed
    else
      saved += 0.1 * removed
    end
  end
end

med = removed_at_cold.sort[removed_at_cold.size / 2].to_i
printf "calls %d, cold %d (%.1f%%); old results at a cold call: median %d tokens\n", calls_n, cold_n, 100.0 * cold_n / calls_n, med
printf "upper bound of the saving: %.1f%% of the weighted cost\n", 100 * saved / total
printf "best single cut a segment, knowing the future: %.1f%%\n", 100 * oracle / total
RULES.each { |(n, sh), g| printf "cut at old >= %dk tokens and >= %d%% of context: %+.1f%%\n", n / 1000, sh * 100, 100 * g / total }
printf "reads of a file already read in an earlier turn: %d of %d (%.0f%%)\n", rereads, reads, 100.0 * rereads / reads
