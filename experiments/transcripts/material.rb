# What the material in the context costs, and the bound of a design where it never enters the context (the agent works
# on it through Ruby and sees only answers). Reads only. Prices are weights relative to new input: cache write 1.25,
# cache read 0.1, output 5. A tool result is written to the cache once, by the call after it arrives, and read again
# by every later call of its context, until a compaction.
#   TRANSCRIPTS=dir PROJ=glob ruby experiments/transcripts/material.rb
require "json"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))
BYTES_PER_TOKEN = 3.5
CATS = %w[test search read rws other own prompt].freeze

def category(name, input)
  return "search" if %w[Grep Glob LS].include?(name)
  return "read" if name == "Read"
  return "other" unless name == "Bash"

  cmd = input["command"].to_s.sub(/\A\s*cd [^&;]+(&&|;)\s*/, "")
  return "rws" if cmd.match?(/\brws ruby\b/)
  return "test" if cmd.match?(/\b(make|rake|rspec|pytest|minitest|go test|cargo test|npm (run )?test)\b|_test\.rb|-Itest/)
  return "search" if cmd.match?(/\A(rg|grep|find|ls|wc|tree|git (status|log|show|diff|grep|ls-files))\b/)
  return "read" if cmd.match?(/\A(cat|sed -n|head|tail|nl)\b/)

  "other"
end

def shown(content)
  return content.to_s unless content.is_a?(Array)

  content.map { _1.is_a?(Hash) ? _1["text"].to_s : _1.to_s }.join
end

cost = 0.0
parts = Hash.new(0.0)
first_ctx = 0.0
writes = Hash.new(0.0)
rereads = Hash.new(0.0)
files = 0
Dir.glob("#{ROOT}/#{ENV.fetch('PROJ', '*')}/**/*.jsonl").each do |path|
  files += 1
  uses = {}
  seen = {}
  live = Hash.new(0.0)
  fresh = Hash.new(0.0)
  first = nil
  File.foreach(path) do |line|
    j = JSON.parse(line) rescue next
    case j["type"]
    when "system"
      if j["subtype"] == "compact_boundary"
        live.clear
        fresh.clear
      end
    when "assistant"
      msg = j["message"] || {}
      Array(msg["content"]).each do |c|
        next unless c.is_a?(Hash)

        uses[c["id"]] = category(c["name"], c["input"] || {}) if c["type"] == "tool_use"
        fresh["own"] += (c["text"] || c["thinking"] || JSON.generate(c["input"] || {})).to_s.bytesize / BYTES_PER_TOKEN
      end
      next if seen[msg["id"]] || !(u = msg["usage"])

      seen[msg["id"]] = true
      cost += u["input_tokens"].to_i + 1.25 * u["cache_creation_input_tokens"].to_i + 0.1 * u["cache_read_input_tokens"].to_i +
              5 * u["output_tokens"].to_i
      parts["new input"] += u["input_tokens"].to_i
      parts["cache write"] += 1.25 * u["cache_creation_input_tokens"].to_i
      parts["cache read"] += 0.1 * u["cache_read_input_tokens"].to_i
      parts["output"] += 5 * u["output_tokens"].to_i
      ctx = u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i
      first ||= ctx
      first_ctx += 0.1 * [first, ctx].min
      CATS.each do |k|
        writes[k] += fresh[k]
        rereads[k] += live[k]
        live[k] += fresh[k]
        fresh[k] = 0.0
      end
    when "user"
      content = j.dig("message", "content")
      fresh["prompt"] += content.bytesize / BYTES_PER_TOKEN if content.is_a?(String)
      Array(content).each do |c|
        fresh["prompt"] += c["text"].to_s.bytesize / BYTES_PER_TOKEN if c.is_a?(Hash) && c["type"] == "text"
        next unless c.is_a?(Hash) && c["type"] == "tool_result"

        fresh[uses[c["tool_use_id"]] || "other"] += shown(c["content"]).bytesize / BYTES_PER_TOKEN
      end
    end
  end
end

pct = ->(x) { format("%.1f%%", 100 * x / cost) }
puts "#{files} transcripts, weighted cost #{cost.round} (new-input units)"
CATS.each do |k|
  puts format("%-7s written once %s, read again %s", k, pct.(1.25 * writes[k]), pct.(0.1 * rereads[k]))
end
mech = %w[test search].sum { 1.25 * writes[_1] + 0.1 * rereads[_1] }
read = 0.1 * rereads["read"]
puts "bound, tests and searches answered in Ruby (only answers enter): #{pct.(mech)}"
puts "bound, files read once outside the context (their re-reads saved): #{pct.(read)}"
puts "both: #{pct.(mech + read)}"
puts "cost by part: #{parts.transform_values { pct.(_1) }}"
puts "the first call's context (system prompt, tools, CLAUDE.md, first prompt) read again by every call: #{pct.(first_ctx)}"
puts "tool results in all: #{pct.((CATS - %w[own prompt]).sum { 1.25 * writes[_1] + 0.1 * rereads[_1] })}"
