# Judges two arms of forks (docs/design/ruby-behind.md 21, 24): each fork's own weighted calls plus what it leaves in
# the context at 0.1 x 38 a token; by history size and in all.
#   ruby experiments/sessions/judge.rb OUT A B
require "json"

REREAD = 38
out, a, b = ARGV
rs = File.readlines(File.join(__dir__, "results", "#{out}.jsonl")).map { JSON.parse(_1) }
ctx = ->(c) { c["input"].to_i + c["cache_write"].to_i + c["cache_read"].to_i }
w = ->(c) { c["input"].to_i + 1.25 * c["cache_write"].to_i + 0.1 * c["cache_read"].to_i + 5 * c["output"].to_i }
foot = ->(r) { ctx.(r["calls"].last) + r["calls"].last["output"].to_i - ctx.(r["calls"].first) }
cost = ->(r) { r["calls"].sum(&w) + 0.1 * REREAD * foot.(r) }
med = ->(s) { s = s.sort; s.empty? ? 0 : s.size.odd? ? s[s.size / 2] : (s[s.size / 2 - 1] + s[s.size / 2]) / 2.0 }
all = []
groups = rs.group_by { _1["history"] }.sort_by { _2[0]["context_at_fork"] }
groups.each do |h, xs|
  pa = xs.select { _1["arm"] == a }
  pb = xs.select { _1["arm"] == b }
  pairs = pa.filter_map { |x| y = pb.find { _1["task"] == x["task"] }; [x, y] if y && x["success"] && y["success"] }
  rat = pairs.map { |x, y| cost.(y) / cost.(x) }
  all.concat(rat)
  printf "%-5s %3dk: ok %s %d %s %d | cost %s %.0f %s %.0f (%+.0f%%) | calls %d %d | left %.0f %.0f | first %.0f %.0f | %s lower %d/%d, median %.2f\n",
         h, xs[0]["context_at_fork"] / 1000, a, pa.count { _1["success"] }, b, pb.count { _1["success"] }, a, pa.sum(&cost), b,
         pb.sum(&cost), 100 * (pb.sum(&cost) / pa.sum(&cost) - 1), pa.sum { _1["model_calls"] }, pb.sum { _1["model_calls"] },
         pa.sum(&foot) / pa.size, pb.sum(&foot) / pb.size, pa.sum { w.(_1["calls"][0]) }, pb.sum { w.(_1["calls"][0]) }, b, rat.count { _1 < 1 }, rat.size, med.(rat)
end
printf "all: %s lower %d/%d, median %.2f\n", b, all.count { _1 < 1 }, all.size, med.(all)
rs.reject { _1["success"] }.each { puts "failed: #{_1['history']} #{_1['task']} #{_1['arm']} #{_1['why']}" }
