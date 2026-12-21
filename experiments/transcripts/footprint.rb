# What fills the context, priced by what it costs over the rest of its session (docs/design/ruby-behind.md 21). A
# token added to the context is written once (1.25) and read again by every later call up to the next compaction
# (0.1 each); the growth between two calls is split into the model's own output of the call before (thinking, text,
# tool inputs) and what arrived for the call after (tool results by kind, reminders, the person's text), the latter
# in proportion to its characters. Reads only; all local Claude Code transcripts.
#   ruby experiments/transcripts/footprint.rb
require "json"
cost = Hash.new(0.0)
def kind(use)
  i = use["input"] || {}
  case use["name"]
  when "Read" then "Read"
  when "Grep", "Glob" then "Grep/Glob"
  when "Bash"
    c = i["command"].to_s
    c.match?(/\brax ruby\b/) ? "Bash: rax ruby" : c.match?(/python|ruby -e|ruby -r|ruby - |<<'?EOF/) ? "Bash: inline script" :
      c.match?(/make |test|rspec|pytest/) ? "Bash: tests" : c.match?(/\A\s*(cd \S+ && )?(git|gh) /) ? "Bash: git" : "Bash: other"
  when "Edit", "Write" then "Edit/Write"
  when "Agent", "Task" then "Agent result"
  else use["name"].to_s.start_with?("mcp__") ? "MCP" : use["name"].to_s
  end
end
Dir.glob(File.expand_path("~/.claude/projects/**/*.jsonl")).each do |p|
  calls = [] # [usage, {source => chars} arriving before this call]
  idx = {}
  pending = Hash.new(0)
  names = {}
  segs = [[]]
  File.foreach(p) do |l|
    j = JSON.parse(l) rescue next
    (segs << []; idx.clear; next) if j["type"] == "system" && j["subtype"] == "compact_boundary"
    m = j["message"]
    next unless m.is_a?(Hash)
    if j["type"] == "user"
      c = m["content"]
      if c.is_a?(Array)
        c.each do |b|
          next unless b.is_a?(Hash)
          if b["type"] == "tool_result"
            n = b["content"].is_a?(Array) ? b["content"].sum { _1.is_a?(Hash) ? _1["text"].to_s.size : 0 } : b["content"].to_s.size
            pending[names[b["tool_use_id"]] || "other tool"] += n
          else
            pending[b["text"].to_s.include?("<system-reminder>") ? "reminders" : "person"] += b["text"].to_s.size
          end
        end
      else
        pending[c.to_s.include?("<system-reminder>") || j["isMeta"] ? "reminders" : "person"] += c.to_s.size
      end
    elsif j["type"] == "assistant"
      Array(m["content"]).each { |b| names[b["id"]] = kind(b) if b.is_a?(Hash) && b["type"] == "tool_use" }
      next unless (u = m["usage"])
      if idx[m["id"]]
        segs.last[idx[m["id"]]][0] = u
      else
        idx[m["id"]] = segs.last.size
        segs.last << [u, pending]
        pending = Hash.new(0)
      end
    end
  end
  segs.each do |seg|
    ctx = seg.map { |u, _| u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i }
    (1...seg.size).each do |k|
      d = ctx[k] - ctx[k - 1]
      next unless d > 0
      later = seg.size - k - 1
      price = 1.25 + 0.1 * later
      own = [seg[k - 1][0]["output_tokens"].to_i, d].min
      cost["model's own output (thinking, text, tool inputs)"] += own * price
      rest = d - own
      src = seg[k][1]
      tot = src.values.sum
      if tot.zero?
        cost["unattributed"] += rest * price
      else
        src.each { |s, n| cost[s] += rest * price * n / tot }
      end
    end
  end
end
t = cost.values.sum
cost.sort_by { -_2 }.each { |k, v| printf "%-52s %5.1f%%\n", k, 100 * v / t }
