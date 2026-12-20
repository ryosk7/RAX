# Replays the transcripts as if the context were dropped every N calls and the work went on from a handover of H
# tokens kept outside the context. Reads only; prints the input tokens against the recorded ones.
#   F: a transcript's first call (system prompt, tools, instructions, the first prompt), paid again at each restart.
#   A call's own growth (its new results, text and prompts) is the recorded growth since the restart.
#   WRITE: at each restart, one more call at the size the context had, to write the handover (as a compaction does).
#   RELOOK: calls the model makes after a restart to look again, each at the restarted size.
require "json"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))

def calls(path)
  seen = {}
  out = []
  File.foreach(path) do |line|
    next unless line.include?('"type":"assistant"')

    j = JSON.parse(line) rescue next
    id = j.dig("message", "id")
    u = j.dig("message", "usage")
    next unless j["type"] == "assistant" && id && u && !seen[id]

    seen[id] = true
    out << u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i
  end
  out
end

def replay(ts, n, h, write, relook)
  f = ts.first
  total = 0
  grown = 0
  ts.each_with_index do |t, i|
    if i.positive? && (i % n).zero?
      total += ts[i - 1] if write
      grown = 0
      total += relook * (f + h)
    end
    grown += [t - ts[i - 1], 0].max if i.positive? && (i % n) != 0
    total += i < n ? t : f + h + grown
  end
  total
end

# The context is dropped when a call would carry more than WINDOW tokens (an auto-compaction threshold); the
# compaction itself is one call at the full size, then the work goes on from F + H.
def replay_window(ts, window, h)
  f = ts.first
  total = 0
  base = nil # recorded size where the current restarted context began
  start = f + h
  ts.each_with_index do |t, i|
    sim = base ? start + [t - base, 0].max : t
    if sim > window
      total += sim # the compaction call
      base = t
      sim = start
    end
    total += sim
  end
  total
end

all = Dir.glob("#{ROOT}/#{ENV.fetch('PROJ', '*')}/**/*.jsonl").map { calls(_1) }.reject(&:empty?)
recorded = all.sum(&:sum)
puts "transcripts #{all.size}, calls #{all.sum(&:size)}, recorded input #{recorded}"
[[25, 5_000], [25, 10_000], [25, 20_000], [50, 10_000], [15, 10_000]].each do |n, h|
  [[false, 0], [true, 0], [true, 2]].each do |write, relook|
    sim = all.sum { replay(_1, n, h, write, relook) }
    printf "N=%-3d H=%-6d write=%-5s relook=%d  input %13d  %+6.1f%%\n", n, h, write, relook, sim,
           100.0 * (sim - recorded) / recorded
  end
end
[[100_000, 5_000], [100_000, 10_000], [100_000, 20_000], [150_000, 10_000]].each do |w, h|
  sim = all.sum { replay_window(_1, w, h) }
  printf "window=%-7d H=%-6d  input %13d  %+6.1f%%\n", w, h, sim, 100.0 * (sim - recorded) / recorded
end
