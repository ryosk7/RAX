# Where the input tokens of Claude Code sessions go, from the local transcripts (PROJ=glob narrows to projects).
# Reads only and prints figures. Tool results are estimated at 3.5 bytes a token; attachments are left out, as they
# are the system prompt counted in each context's first call.
require "json"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))
BYTES_PER_TOKEN = 3.5 # an estimate for tool results; calibrated below against the measured growth

def kind(name, input)
  return name unless name == "Bash"

  cmd = input["command"].to_s.strip
  first = cmd.split(/\s+/).first.to_s
  case cmd
  when /\A(rg|grep)\b/, /\|\s*(rg|grep)\b/ then "Bash:grep"
  when /\A(cat|head|tail|sed -n|nl|wc)\b/ then "Bash:read"
  when /\A(ls|find|tree|du)\b/ then "Bash:list"
  when /\Agit\b/ then "Bash:git"
  when /\b(make|rake|test|pytest|npm (run )?test|bundle exec|minitest)\b/ then "Bash:build/test"
  when /\brax\b/ then "Bash:rax"
  when /\A(cd|~|\/|\.)/ then "Bash:#{first.split('/').last[0, 12]}"
  else "Bash:other"
  end
end

calls_total = 0
input_total = 0
first_total = 0
carry = Hash.new(0)       # tokens re-read later, by kind
added = Hash.new(0)       # tokens added once, by kind
count = Hash.new(0)
reread_files = Hash.new(0) # bytes of Read results for a path read before in the same file
reads = 0
rereads = 0
sessions = 0
long = 0
compactions = 0
per_call_by_pos = Hash.new { |h, k| h[k] = [] }
growth_tokens = 0
growth_bytes = 0

Dir.glob("#{ROOT}/#{ENV.fetch("PROJ", "*")}/**/*.jsonl").each do |path|
  calls = []           # [tokens]
  results = []         # [kind, tokens, call index when added, segment]
  names = {}
  seen = {}
  segment = 0
  seg_first = {}
  read_seen = Hash.new(0)
  pending_bytes = 0
  File.foreach(path) do |line|
    next unless line.include?('"type":"assistant"') || line.include?('"type":"user"') || line.include?("compact_boundary") || line.include?('"type":"attachment"')

    j = JSON.parse(line) rescue next
    if j["type"] == "system" && j["subtype"] == "compact_boundary"
      segment += 1
      compactions += 1
      next
    end
    content = j.dig("message", "content")
    if j["type"] == "attachment"
      next
    end
    if j["type"] == "user" && content.is_a?(String)
      results << ["(prompt/reminder)", content.bytesize / BYTES_PER_TOKEN, calls.size, segment]
    end
    if j["type"] == "assistant"
      id = j.dig("message", "id")
      u = j.dig("message", "usage")
      if id && u && !seen[id]
        seen[id] = true
        t = u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i
        if calls.any? && seg_first[segment]
          growth_tokens += t - calls.last[0] if calls.last[1] == segment && t > calls.last[0]
          growth_bytes += pending_bytes if calls.last[1] == segment && t > calls.last[0]
        end
        pending_bytes = 0
        seg_first[segment] ||= t
        calls << [t, segment]
      end
      Array(content).each do |c|
        next unless c.is_a?(Hash)
        if c["type"] == "tool_use"
          results << ["(model) #{c['name'][0, 14]} input", c["input"].to_json.bytesize / BYTES_PER_TOKEN, calls.size, segment]
        elsif c["type"] == "text" || c["type"] == "thinking"
          results << ["(model) #{c['type']}", (c["text"] || c["thinking"]).to_s.bytesize / BYTES_PER_TOKEN, calls.size, segment]
        end
        next unless c["type"] == "tool_use"

        names[c["id"]] = [kind(c["name"], c["input"] || {}), c["name"], (c["input"] || {})["file_path"]]
      end
    elsif j["type"] == "user" && content.is_a?(Array)
      content.each do |c|
        next unless c.is_a?(Hash) && c["type"] == "tool_result"

        shown = c["content"]
        shown = shown.map { _1.is_a?(Hash) ? _1["text"].to_s : _1.to_s }.join if shown.is_a?(Array)
        bytes = shown.to_s.bytesize
        pending_bytes += bytes
        k, name, file = names[c["tool_use_id"]] || ["unknown", nil, nil]
        if name == "Read" && file
          reads += 1
          if read_seen[file].positive?
            rereads += 1
            reread_files[:bytes] += bytes
          end
          read_seen[file] += 1
        end
        results << [k, bytes / BYTES_PER_TOKEN, calls.size, segment]
      end
    end
  end
  next if calls.empty?

  sessions += 1
  long += 1 if calls.size >= 30
  calls_total += calls.size
  input_total += calls.sum(&:first)
  first_total += calls.sum { |_, s| seg_first[s] }
  calls.each_with_index { |(t, _), i| per_call_by_pos[[i / 25, 8].min] << t }
  # A result added before call i is re-read by every later call in its segment.
  results.each do |k, tok, at, seg|
    n = calls.each_with_index.count { |(_, s), i| i >= at && s == seg }
    carry[k] += tok * n
    added[k] += tok
    count[k] += 1
  end
end

ratio = growth_bytes.zero? ? 0 : growth_bytes.fdiv(growth_tokens)
puts "sessions (files) #{sessions}, with 30+ calls #{long}, calls #{calls_total}, compactions #{compactions}"
puts "input tokens #{input_total}; of which each segment's first call repeated (fixed part, upper bound) #{first_total} " \
     "(#{(100.0 * first_total / input_total).round(1)}%)"
puts "measured growth: #{growth_tokens} tokens for #{growth_bytes} result bytes => #{ratio.round(2)} bytes/token " \
     "(results plus the model's own output and prompts)"
puts "\ninput tokens per call, by position in the session:"
per_call_by_pos.sort.each { |b, ts| puts format("  calls %3d-%-4s avg %7d  (n=%d)", b * 25, b == 8 ? "+" : b * 25 + 24, ts.sum / ts.size, ts.size) }
puts "\ntool results: added once, and re-read by later calls (estimated tokens at #{BYTES_PER_TOKEN} bytes/token):"
tot = carry.values.sum
carry.sort_by { -_2 }.first(24).each do |k, v|
  puts format("  %-18s n=%6d  added %10d  re-read %12d  (%4.1f%% of re-read)", k, count[k], added[k], v, 100.0 * v / tot)
end
puts format("  all re-read %d = %.1f%% of all input tokens", tot, 100.0 * tot / input_total)
puts "\nRead calls #{reads}; of a file already read in the same transcript #{rereads} " \
     "(#{(100.0 * rereads / [reads, 1].max).round(1)}%), #{reread_files[:bytes]} bytes"

share = per_call_by_pos.sum { |b, ts| b.zero? ? 0 : ts.sum }
puts "\ninput tokens in calls after the 25th of a transcript: #{(100.0 * share / input_total).round(1)}%"
