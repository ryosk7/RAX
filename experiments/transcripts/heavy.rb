# Where the model reads a lot and works it out (docs/design/ruby-behind.md 12). Each tool result is charged what it
# costs in the context (written once at 1.25, read again at 0.1 by every later call) plus what the next call writes
# (output at 5, then kept in the context the same way): the reading and the working out of what was read. Results
# are grouped by what was read and by size. Reads only; all local Claude Code transcripts.
#   ruby experiments/transcripts/heavy.rb
require "json"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))
SIZES = [[2_000, "<2K"], [8_000, "2-8K"], [32_000, "8-32K"], [Float::INFINITY, ">32K"]].freeze

def text_of(c) = c.is_a?(Array) ? c.map { _1.is_a?(Hash) ? _1["text"].to_s : "" }.join : c.to_s

def what(use)
  i = use["input"] || {}
  case use["name"]
  when "Read"
    f = i["file_path"].to_s
    f.end_with?(".md") ? "read doc (.md)" : f.match?(/\.(rb|py|js|ts|go|rs|c|h|java)\z/) ? "read code" : "read other file"
  when "Grep", "Glob" then "search"
  when "Bash"
    c = i["command"].to_s
    if c.match?(/make |test|pytest|rspec|minitest|npm (run )?test|cargo test|go test/) then "tests"
    elsif c.match?(/\A\s*(cd \S+\s*&&\s*)?(cat|sed -n|head|tail|nl|less)\b/)
      c.match?(/\.md\b/) ? "read doc (.md)" : "read code or file (shell)"
    elsif c.match?(/\A\s*(cd \S+\s*&&\s*)?(grep|rg|find|git grep|ls)\b/) then "search"
    elsif c.match?(/\A\s*(cd \S+\s*&&\s*)?git\b/) then "git"
    else "other command"
    end
  when "WebFetch", "WebSearch" then "web"
  when "Task", "Agent" then "subagent"
  else use["name"].to_s.start_with?("mcp__") ? "mcp" : "other tool"
  end
end

total = 0.0
by = Hash.new { |h, k| h[k] = [0.0, 0.0, 0] }
Dir.glob("#{ROOT}/**/*.jsonl").each do |path|
  calls = {}
  order = []
  results = {}
  File.foreach(path) do |line|
    j = JSON.parse(line) rescue next
    if j["type"] == "assistant" && j["message"].is_a?(Hash)
      m = j["message"]
      c = calls[m["id"]] ||= (order << m["id"]; { uses: [], u: nil })
      Array(m["content"]).each { |b| c[:uses] << b if b.is_a?(Hash) && b["type"] == "tool_use" }
      c[:u] = m["usage"] if m["usage"]
    elsif j["type"] == "user"
      Array(j.dig("message", "content")).each do |r|
        results[r["tool_use_id"]] = text_of(r["content"]).bytesize if r.is_a?(Hash) && r["type"] == "tool_result"
      end
    end
  end
  list = order.map { calls[_1] }.select { _1[:u] }
  n = list.size
  list.each_with_index do |c, k|
    u = c[:u]
    total += u["input_tokens"].to_i + 1.25 * u["cache_creation_input_tokens"].to_i +
             0.1 * u["cache_read_input_tokens"].to_i + 5 * u["output_tokens"].to_i
    next if c[:uses].empty? || k + 1 >= n

    later = n - k - 2
    nxt = list[k + 1][:u]["output_tokens"].to_i
    work = nxt * (5 + 0.1 * later) / c[:uses].size
    c[:uses].each do |use|
      bytes = results[use["id"]] or next
      tokens = bytes / 3.5
      size = SIZES.find { bytes < _1[0] }[1]
      key = [what(use), size]
      by[key][0] += tokens * (1.25 + 0.1 * later)
      by[key][1] += work
      by[key][2] += 1
    end
  end
end

puts format("all transcripts, weighted cost %.0f", total)
puts "what was read            size    results  reading  working out  both"
by.sort_by { -(_2[0] + _2[1]) }.first(Integer(ENV.fetch("TOP", "24"))).each do |(kind, size), (read, work, count)|
  puts format("%-24s %-6s %8d %7.1f%% %10.1f%% %6.1f%%", kind, size, count, 100 * read / total, 100 * work / total,
              100 * (read + work) / total)
end
kinds = Hash.new { |h, k| h[k] = [0.0, 0.0] }
by.each { |(kind, _), (r, w, _)| kinds[kind][0] += r; kinds[kind][1] += w }
puts "", "by kind, all sizes:"
kinds.sort_by { -_2.sum }.each { |k, (r, w)| puts format("%-26s reading %5.1f%%  working out %5.1f%%", k, 100 * r / total, 100 * w / total) }
puts format("sum: reading %.1f%%, working out %.1f%%", 100 * by.values.sum { _1[0] } / total, 100 * by.values.sum { _1[1] } / total)
