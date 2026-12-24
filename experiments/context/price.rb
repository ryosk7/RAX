# frozen_string_literal: true

# What would it save to take a block of AGENTS.md or CLAUDE.md out of the context every call reads, and let the agent
# look it up through .rws when it needs it? Free: it reads this repository's local Claude Code transcripts, calls no
# model, and prints only aggregate figures.
#
# For each block (a paragraph, or an item of a list) of the current AGENTS.md and CLAUDE.md:
# - kept: the block's tokens are written to the cache once per session and read again by every call of the session.
# - moved: in each session that used the block, one more call reads the context, writes the block as a tool result
#   (with its call) and reads it again in the calls after; sessions that did not use it pay nothing.
# A session used a block if the model's own output (its text and tool inputs) holds a word of one of the block's code
# spans, paths or decision ids (with the rax names of before D-0033 counted too). That counts a use whenever the word
# came from anywhere, so the uses are an upper bound and the saving a lower bound. Blocks with no such word cannot be
# judged and are listed apart. A session counts for a block only if it began after the block's first commit.
#
# Prices (USD per million tokens, Opus 5.5, as docs/design/ruby-behind.md 32 took them): input 4, cache read 0.20,
# cache write 5 (five minutes) or 8 (one hour), output 20. Tokens of a block are its characters / 4.
#   ruby experiments/context/price.rb   (TRANSCRIPTS=dir to read other transcripts)
require "json"
require "open3"
require "time"

ROOT = File.expand_path("../..", __dir__)
DIRS = Dir.glob(File.join(File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects")), "-home-olares-dev-rax*"))
PRICE = { input: 4.0, read: 0.20, write5: 5.0, write1h: 8.0, output: 20.0 }.transform_values { _1 / 1e6 }
LOOKUP_OUT = 150 # output tokens of the lookup call, as a call of `rws ruby -e 'Decisions["D-0026"]'` is short

Block = Data.define(:id, :file, :line, :text) do
  def tokens = (text.size / 4.0).round

  # The words that show the block was used: code spans, paths and decision ids, and their names before D-0033.
  def words
    found = text.scan(/`([^`]+)`/).flatten.flat_map { _1.scan(/[A-Za-z_.\/][\w.\/:\[\]"'-]{3,}/) } +
            text.scan(%r{\b(?:core|agents|test|docs|box|bin|experiments)/[\w./-]+}) + text.scan(/\bD-\d{4}\b/)
    found = found.map { _1.sub(/[.,:;)]+\z/, "") }.reject { _1.size < 4 }.uniq
    (found + found.map { _1.gsub("rws", "rax").gsub("RWS", "Rax") }).uniq
  end
end

def blocks
  %w[AGENTS.md CLAUDE.md].flat_map do |file|
    lines = File.readlines(File.join(ROOT, file))
    out = []
    current = nil
    lines.each_with_index do |l, i|
      starts = l.strip.empty? ? nil : (current.nil? || l.start_with?("- ") || l.start_with?("#") ? i : nil)
      if l.strip.empty? || l.start_with?("<!--")
        current = nil
        next
      end
      if starts
        current = { line: i + 1, text: +"" }
        out << current
      end
      current[:text] << l
    end
    out.reject { _1[:text].strip == "@AGENTS.md" }.map.with_index(1) do |b, n|
      Block.new(id: "#{file.sub('.md', '')}-#{n}", file:, line: b[:line], text: b[:text])
    end
  end
end

def first_date(block)
  line = block.text.lines.first.strip[0, 60]
  [line, line.gsub("rws", "rax").gsub("RWS", "RAX")].uniq.filter_map do |s|
    out, = Open3.capture2("git", "-C", ROOT, "log", "--reverse", "--format=%aI", "-S", s, "--", block.file)
    out.lines.first&.then { Time.parse(_1) }
  end.min || Time.now
end

# One transcript as a session: its start, its calls' usage (one per message id) and the model's output text.
Session = Data.define(:file, :sidechain, :start, :calls, :output)

def read_session(path)
  calls = {}
  output = +""
  start = nil
  sidechain = path.include?("/subagents/")
  File.foreach(path) do |l|
    next unless l.include?('"type":"assistant"')

    j = JSON.parse(l) rescue next
    next unless j["type"] == "assistant" && (m = j["message"]).is_a?(Hash)

    start ||= (Time.parse(j["timestamp"]) rescue nil)
    calls[m["id"]] = m["usage"] if m["usage"]
    Array(m["content"]).each do |c|
      output << c["text"].to_s << "\n" if c["type"] == "text"
      output << JSON.generate(c["input"]) << "\n" if c["type"] == "tool_use"
    end
  end
  start && Session.new(path, sidechain, start, calls.values, output)
end

def cost(u)
  w = u["cache_creation"] || {}
  u["input_tokens"].to_i * PRICE[:input] + u["cache_read_input_tokens"].to_i * PRICE[:read] +
    w["ephemeral_5m_input_tokens"].to_i * PRICE[:write5] + w["ephemeral_1h_input_tokens"].to_i * PRICE[:write1h] +
    u["output_tokens"].to_i * PRICE[:output]
end

def context(u) = u["input_tokens"].to_i + u["cache_read_input_tokens"].to_i + u["cache_creation_input_tokens"].to_i

sessions = DIRS.flat_map { Dir.glob(File.join(_1, "**", "*.jsonl")) }.filter_map { read_session(_1) }
                .reject { _1.calls.empty? }
total = sessions.sum { |s| s.calls.sum { cost(_1) } }
puts "#{sessions.size} transcripts (#{sessions.count(&:sidechain)} of subagents), " \
     "#{sessions.sum { _1.calls.size }} model calls, #{format('%.2f', total)} USD at the prices above"

rows = blocks.map do |b|
  since = first_date(b)
  mine = sessions.select { _1.start >= since }
  words = b.words
  used = words.empty? ? nil : mine.select { |s| words.any? { s.output.include?(_1) } }
  kept = mine.sum { |s| b.tokens * (PRICE[:write1h] + PRICE[:read] * s.calls.size) }
  moved = Array(used).sum do |s|
    ctx = s.calls.map { context(_1) }.sort
    median = ctx[ctx.size / 2]
    result = b.tokens + 100
    median * PRICE[:read] + LOOKUP_OUT * PRICE[:output] + result * PRICE[:write1h] +
      result * PRICE[:read] * (s.calls.size / 2.0)
  end
  { id: b.id, line: b.line, tokens: b.tokens, sessions: mine.size, used: used&.size, kept:, moved:,
    first: b.text.lines.first.strip[0, 70] }
end

puts
puts format("%-10s %5s %6s %8s %6s %9s %9s %9s  %s", "block", "line", "tokens", "sessions", "used", "kept USD",
            "moved USD", "saves", "starts with")
rows.each do |r|
  saves = r[:used] ? r[:kept] - r[:moved] : nil
  puts format("%-10s %5d %6d %8d %6s %9.3f %9s %9s  %s", r[:id], r[:line], r[:tokens], r[:sessions],
              r[:used] || "-", r[:kept], r[:used] ? format("%.3f", r[:moved]) : "-",
              saves ? format("%.3f", saves) : "-", r[:first])
end
judged = rows.select { _1[:used] }
gain = judged.sum { [_1[:kept] - _1[:moved], 0].max }
unjudged = rows.reject { _1[:used] }.sum { _1[:kept] }
puts
puts "kept, all blocks: #{format('%.3f', rows.sum { _1[:kept] })} USD (#{format('%.2f', 100 * rows.sum { _1[:kept] } / total)}% of the total)"
puts "saved by moving the blocks where moving pays: #{format('%.3f', gain)} USD (#{format('%.2f', 100 * gain / total)}%)"
puts "kept by the blocks that cannot be judged: #{format('%.3f', unjudged)} USD (#{format('%.2f', 100 * unjudged / total)}%)"

# The ceiling: every block, and the SessionStart hook's summary, in every session from the start, taken out at no cost
# of looking up. No change to these files can save more than this.
hook = 1412 / 4 # the summary `rws hook session-start` printed for this repository on 2026-12-24, in bytes / 4
all_tokens = blocks.sum(&:tokens) + hook
ceiling = sessions.sum { |s| all_tokens * (PRICE[:write1h] + PRICE[:read] * s.calls.size) }
mains = sessions.reject(&:sidechain)
main_ceiling = mains.sum { |s| all_tokens * (PRICE[:write1h] + PRICE[:read] * s.calls.size) }
main_total = mains.sum { |s| s.calls.sum { cost(_1) } }
puts "ceiling, #{all_tokens} tokens in every session: #{format('%.2f', ceiling)} USD (#{format('%.2f', 100 * ceiling / total)}% " \
     "of all; #{format('%.2f', 100 * main_ceiling / main_total)}% of the main sessions' #{format('%.2f', main_total)} USD)"
