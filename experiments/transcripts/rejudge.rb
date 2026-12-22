# Judges two arms of a results file in dollars, from Claude Code's own transcripts (docs/design/ruby-behind.md 33).
# The run records before section 33 hold only the stream's first usage of each call, which leaves out most of its
# output; their calls' cache reads, writes and inputs are right, so they find each run's own calls in the
# transcripts, and the transcripts give the rest: whole output, the cache writes by lifetime and the model. The
# subagents of a run are all the messages of its session's subagent transcripts (the records miss some calls). Prices: G5P::PRICES. The first main
# call is left out: it writes the copied or forked history, which a real session has cached. Pairs count only when
# both runs succeeded.
#   ruby experiments/transcripts/rejudge.rb OUT A B [RESULTS_DIR]
require "json"
require_relative "../g5p/run"

out, a, b, dir = ARGV
abort "usage: rejudge.rb OUT A B [RESULTS_DIR]" unless b
dir ||= File.expand_path("../sessions/results", __dir__)
records = File.readlines(File.join(dir, "#{out}.jsonl")).map { JSON.parse(_1) }
records += File.readlines(File.join(dir, "workR.jsonl")).map { JSON.parse(_1) }.select { _1["arm"] == a } if %w[workQ shipped].include?(out)

key = ->(input, write, read) { [input.to_i, write.to_i, read.to_i] }
rec_key = ->(c) { key[c["input"], c["cache_write"], c["cache_read"]] }
msg_key = ->(m) { u = m["usage"]; key[u["input_tokens"], u["cache_creation_input_tokens"], u["cache_read_input_tokens"]] }
call = lambda do |m|
  u = m["usage"]
  { "input" => u["input_tokens"], "cache_read" => u["cache_read_input_tokens"], "output" => u["output_tokens"],
    "write_5m" => u.dig("cache_creation", "ephemeral_5m_input_tokens").to_i, "write_1h" => u.dig("cache_creation", "ephemeral_1h_input_tokens").to_i,
    "cache_write" => u["cache_creation_input_tokens"], "model" => m["model"] }
end

# Every main transcript of the test projects: its assistant messages in order, and where each message key occurs.
sessions = Dir[File.expand_path("~/.claude/projects/-tmp-rax-sess-*/*.jsonl")].to_h do |f|
  [f, G5P.final_usage([f]).values.select { _1["usage"]["output_tokens"] }]
end
index = Hash.new { |h, k| h[k] = [] }
sessions.each { |f, ms| ms.each_with_index { |m, i| index[msg_key[m]] << [f, i] } }

found = records.map do |r|
  calls = Array(r["calls"])
  next [r, nil] if calls.empty?

  hit = index[rec_key[calls.first]].find do |f, i|
    ms = sessions[f][i, calls.size]
    ms.size == calls.size && ms.map(&msg_key) == calls.map(&rec_key)
  end
  next [r, nil] unless hit

  f, i = hit
  main = sessions[f][i, calls.size].map(&call)
  subs = Dir[File.join(f.delete_suffix(".jsonl"), "subagents", "*.jsonl")].flat_map { G5P.final_usage([_1]).values }
  agent = subs.map(&call)
  [r, { main:, agent:, usd: main.drop(1).sum { G5P.usd(_1) } + agent.sum { G5P.usd(_1) }, recorded_agent: Array(r["agent"]).size }]
end

lost = found.count { _2.nil? }
med = ->(s) { s = s.sort; s.empty? ? 0 : s.size.odd? ? s[s.size / 2] : (s[s.size / 2 - 1] + s[s.size / 2]) / 2.0 }
all = []
found.group_by { _1[0]["history"] }.sort.each do |h, xs|
  pa = xs.select { _1[0]["arm"] == a && _1[1] }
  pb = xs.select { _1[0]["arm"] == b && _1[1] }
  pairs = pa.filter_map { |x| y = pb.find { _1[0]["task"] == x[0]["task"] }; [x, y] if y && x[0]["success"] && y[0]["success"] }
  next if pairs.empty?

  rat = pairs.map { |x, y| y[1][:usd] / x[1][:usd] }
  all.concat(rat)
  sa = pairs.sum { _1[0][1][:usd] }
  sb = pairs.sum { _1[1][1][:usd] }
  printf "%-5s ok %s %d/%d %s %d/%d | %d pairs: %s $%.2f %s $%.2f (%+.0f%%) | output tokens %d %d | %s lower %d/%d, median %.2f\n",
         h, a, pa.count { _1[0]["success"] }, pa.size, b, pb.count { _1[0]["success"] }, pb.size, pairs.size, a, sa, b, sb, 100 * (sb / sa - 1),
         pairs.sum { |x, _| x[1][:main].sum { _1["output"].to_i } + x[1][:agent].sum { _1["output"].to_i } },
         pairs.sum { |_, y| y[1][:main].sum { _1["output"].to_i } + y[1][:agent].sum { _1["output"].to_i } }, b, rat.count { _1 < 1 }, rat.size, med.(rat)
end
printf "all: %s lower %d/%d, median %.2f%s\n", b, all.count { _1 < 1 }, all.size, med.(all),
       lost.positive? ? " (runs not found: #{lost})" : ""
