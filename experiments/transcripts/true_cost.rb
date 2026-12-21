# The real USD of `experiments/sessions/run.rb work` runs, read from Claude Code's own transcripts, main and subagents:
# the run records undercount the subagents (section 32). Opus 5.5 prices; Haiku 5.5 (prompts up to 100k) for
# messages whose model is Haiku; each cache write at its own TTL's price. The first main call is left out, as it
# writes the copied history, which a real session has cached.
#   ruby experiments/transcripts/true_cost.rb P R [x]
require "json"

PRICES = { "opus" => [4.0, 0.20, 20.0, 5.0, 8.0], "haiku" => [0.10, 0.01, 0.50, 0.125, 0.20] }.freeze

def cost(m)
  u = m["usage"]
  i, r, o, w5, w1 = PRICES[m["model"].to_s.include?("haiku") ? "haiku" : "opus"]
  (u["input_tokens"].to_i * i + u["cache_read_input_tokens"].to_i * r + u["output_tokens"].to_i * o +
   u.dig("cache_creation", "ephemeral_5m_input_tokens").to_i * w5 + u.dig("cache_creation", "ephemeral_1h_input_tokens").to_i * w1) / 1e6
end

def messages(file)
  seen = {}
  File.foreach(file) do |l|
    m = (JSON.parse(l)["message"] rescue nil)
    seen[m["id"]] = m if m.is_a?(Hash) && m["usage"].is_a?(Hash) && m["id"]
  end
  seen
end

a, b, kind = ARGV[0], ARGV[1], ARGV[2] || "x"
root = File.join(Dir.home, ".claude", "projects")
pairs = []
Dir["#{root}/-tmp-rax-sess-*-h?#{kind}0?z-project"].group_by { _1[/sess-\d+-(\d+)-/, 1] }.each do |hist, dirs|
  mains = dirs.to_h { |d| [d, Dir["#{d}/*.jsonl"].map { messages(_1) }.reduce({}, :merge)] }
  counts = Hash.new(0)
  mains.each_value { |m| m.each_key { counts[_1] += 1 } }
  runs = mains.to_h do |d, m|
    own = m.select { |id, _| counts[id] == 1 }.values
    subs = Dir["#{d}/*/subagents/*.jsonl"].flat_map { messages(_1).values }
    [d[/-h(.#{kind}0\d)z-project/, 1], { main: own.drop(1).sum { cost(_1) }, agent: subs.sum { cost(_1) }, calls: own.size, acalls: subs.size,
                                         models: subs.map { _1["model"] }.tally }]
  end
  runs.keys.select { _1.start_with?(a) }.each do |k|
    o = runs[k.sub(a, b)] or next
    pairs << [hist, k[1..], runs[k], o]
  end
end
pairs.sort_by { _1[0, 2] }.each do |h, t, x, y|
  printf "%s %s: %s $%.3f (%d calls) | %s $%.3f (main %d calls $%.3f, agents %d calls $%.3f %s) | %.2f\n", h, t, a, x[:main] + x[:agent], x[:calls], b,
         y[:main] + y[:agent], y[:calls], y[:main], y[:acalls], y[:agent], y[:models].map { |m, n| "#{m.to_s.sub('claude-', '')}:#{n}" }.join(","), (y[:main] + y[:agent]) / (x[:main] + x[:agent])
end
ta = pairs.sum { _1[2][:main] + _1[2][:agent] }
tb = pairs.sum { _1[3][:main] + _1[3][:agent] }
rat = pairs.map { (_1[3][:main] + _1[3][:agent]) / (_1[2][:main] + _1[2][:agent]) }.sort
printf "%d pairs: %s $%.2f, %s $%.2f (%+.0f%%); %s lower in %d, median %.2f\n", pairs.size, a, ta, b, tb, 100 * (tb / ta - 1), b, rat.count { _1 < 1 }, rat[rat.size / 2] || 0
