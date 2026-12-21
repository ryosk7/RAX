# The shape to test (docs/design/ruby-behind.md 14): chains of model calls that write no text and little output and
# only call a tool, in all local Claude Code transcripts. For each chain: its length, what its tools ran, the size
# of their results, and whether a call's command uses something only the previous result could have told (a word
# of 4 or more characters that is in the previous result and in no earlier input of the session). Writes the
# distribution as JSON for the task generator.
#   ruby experiments/transcripts/chains.rb
require "json"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))
OUT_TOKENS = 400
OUT = File.join(__dir__, "chains.json")

def text_of(c) = c.is_a?(Array) ? c.map { _1.is_a?(Hash) ? _1["text"].to_s : "" }.join : c.to_s

def kind(use)
  c = use.dig("input", "command").to_s
  case use["name"]
  when "Read" then "read"
  when "Grep", "Glob" then "search"
  when "Edit", "Write", "MultiEdit" then "edit"
  when "Bash"
    if c.match?(/make |pytest|rspec|rake|_test\.rb|-Itest|npm (run )?test|cargo test|go test|-m unittest/) then "test"
    elsif c.match?(/\bpython3?\b|\bruby\b|\bnode\b/) then "script"
    elsif c.match?(/\A\s*(cd \S+\s*&&\s*)?git\b/) then "git"
    elsif c.match?(/\A\s*(cd \S+\s*&&\s*)?(cat|sed -n|head|tail|nl)\b/) then "read"
    elsif c.match?(/\A\s*(cd \S+\s*&&\s*)?(grep|rg|find|ls)\b/) then "search"
    else "command"
    end
  else "other"
  end
end

total = 0.0
chains = []
Dir.glob("#{ROOT}/**/*.jsonl").each do |path|
  calls = {}
  order = []
  res = {}
  File.foreach(path) do |line|
    j = JSON.parse(line) rescue next
    if j["type"] == "assistant" && j["message"].is_a?(Hash)
      m = j["message"]
      x = calls[m["id"]] ||= (order << m["id"]; { uses: [], text: 0, u: nil })
      Array(m["content"]).each do |b|
        next unless b.is_a?(Hash)

        x[:uses] << b if b["type"] == "tool_use"
        x[:text] += b["text"].to_s.size if b["type"] == "text"
      end
      x[:u] = m["usage"] if m["usage"]
    elsif j["type"] == "user"
      Array(j.dig("message", "content")).each do |r|
        res[r["tool_use_id"]] = text_of(r["content"]) if r.is_a?(Hash) && r["type"] == "tool_result"
      end
    end
  end
  list = order.map { calls[_1] }.select { _1[:u] }
  seen_inputs = +""
  prev_result = ""
  chain = nil
  list.each do |x|
    u = x[:u]
    w = u["input_tokens"].to_i + 1.25 * u["cache_creation_input_tokens"].to_i +
        0.1 * u["cache_read_input_tokens"].to_i + 5 * u["output_tokens"].to_i
    total += w
    mech = !x[:uses].empty? && x[:text] < 40 && u["output_tokens"].to_i < OUT_TOKENS
    input = x[:uses].map { JSON.generate(_1["input"]) }.join(" ")
    if mech
      chain ||= { "calls" => 0, "cost" => 0.0, "kinds" => [], "result_bytes" => [], "needs_previous" => 0 }
      chain["calls"] += 1
      chain["cost"] += w
      chain["kinds"].concat(x[:uses].map { kind(_1) })
      words = input.scan(/[A-Za-z_][\w.\/-]{3,}/).uniq
      chain["needs_previous"] += 1 if words.any? { prev_result.include?(_1) && !seen_inputs.include?(_1) }
    else
      chains << chain if chain && chain["calls"] > 1
      chain = nil
    end
    seen_inputs << input
    prev_result = x[:uses].map { res[_1["id"]].to_s }.join("\n")
    chain["result_bytes"] << prev_result.bytesize if chain
  end
  chains << chain if chain && chain["calls"] > 1
end

calls = chains.sum { _1["calls"] }
cost = chains.sum { _1["cost"] }
lengths = chains.map { _1["calls"] }.sort
kinds = chains.flat_map { _1["kinds"] }.tally.sort_by { -_2 }
needs = chains.sum { _1["needs_previous"] }
bytes = chains.flat_map { _1["result_bytes"] }.sort
puts format("chains of 2+ mechanical calls: %d, %d calls, %.1f%% of the cost", chains.size, calls, 100 * cost / total)
puts "length: median #{lengths[lengths.size / 2]}, 90th #{lengths[(lengths.size * 0.9).to_i]}, max #{lengths.last}"
puts "tools: #{kinds.map { "#{_1} #{_2}" }.join(', ')}"
puts format("calls whose input uses a word only the previous result had: %d of %d (%.0f%%)", needs, calls, 100.0 * needs / calls)
puts "result bytes: median #{bytes[bytes.size / 2]}, 90th #{bytes[(bytes.size * 0.9).to_i]}"
File.write(OUT, JSON.generate({ "lengths" => lengths, "kinds" => kinds.to_h, "needs_previous" => needs.fdiv(calls),
                                "result_bytes" => bytes, "share_of_cost" => cost / total }))
