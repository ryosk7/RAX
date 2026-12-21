# How much of the tool results in the context is never used afterwards (docs/design/ruby-behind.md 22). A word of a
# result (an identifier, path or number of 4 characters or more) is new if nothing before it in the context had it;
# the result is used if one of its new words comes back later in the model's own output (its text or the input of a
# later tool call), and so is each line that has such a word. Every result is priced by what it costs over the rest
# of its session: its characters x (1.25 + 0.1 x the later calls up to the next compaction). Thinking is not in the
# transcripts, so a use only in thinking is not seen: the shares unused are upper bounds. Reads only; all local
# Claude Code transcripts.
# With UNUSED_LOOSE=1 a word need not be new: a line is used if any of its words comes back later, which bounds the
# unused share from below (the default bounds it from above: it judges 62% of the lines an Edit then replaced
# unused, as their words were in the context before).
#   [UNUSED_LOOSE=1] ruby experiments/transcripts/unused.rb
require "json"
require "set"

WORD = %r{[A-Za-z_][\w./:-]{3,}|\d{4,}}
LOOSE = ENV["UNUSED_LOOSE"] == "1"
ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))

def kind(use)
  c = use.dig("input", "command").to_s
  case use["name"]
  when "Read" then "Read"
  when "Grep", "Glob" then "Grep/Glob"
  when "Bash"
    if c.match?(/python|ruby -e|ruby -r|ruby - |<</) then "Bash: inline script"
    elsif c.match?(/make |test|rspec|pytest/) then "Bash: tests"
    elsif c.match?(/\A\s*(cd \S+ && )?(git|gh) /) then "Bash: git"
    else "Bash: other"
    end
  else "other tools"
  end
end

def text(c) = c.is_a?(Array) ? c.map { _1.is_a?(Hash) ? _1["text"].to_s : "" }.join("\n") : c.to_s

# One segment (between compactions) as events: [:result, kind, text], [:out, text], [:call].
def price(events)
  calls_after = Array.new(events.size + 1, 0)
  (events.size - 1).downto(0) { |i| calls_after[i] = calls_after[i + 1] + (events[i][0] == :call ? 1 : 0) }
  last_out = {}
  events.each_with_index { |e, i| e[1].scan(WORD) { last_out[_1] = i } if e[0] == :out }
  seen = Set.new
  rows = []
  events.each_with_index do |e, i|
    case e[0]
    when :out, :prompt then e[1].scan(WORD) { seen << _1 }
    when :result
      _, k, t = e
      w = 1.25 + 0.1 * [calls_after[i] - 1, 0].max
      lines = t.lines
      used_lines = 0
      used_chars = 0
      any = false
      lines.each do |line|
        words = line.scan(WORD)
        hit = words.any? { |x| (LOOSE || !seen.include?(x)) && last_out.fetch(x, -1) > i }
        if hit
          any = true
          used_lines += 1
          used_chars += line.size
        end
      end
      t.scan(WORD) { seen << _1 }
      rows << [k, t.size * w, any ? used_chars * w : 0.0, any]
    end
  end
  rows
end

all = Hash.new { |h, k| h[k] = [0.0, 0.0, 0.0] } # priced chars, priced chars of results never used, of used lines
Dir.glob(File.join(ROOT, "**", "*.jsonl")).each do |path|
  names = {}
  segs = [[]]
  ids = Set.new
  File.foreach(path) do |l|
    j = JSON.parse(l) rescue next
    (segs << []; next) if j["type"] == "system" && j["subtype"] == "compact_boundary"
    m = j["message"]
    next unless m.is_a?(Hash)
    if j["type"] == "user"
      c = m["content"]
      if c.is_a?(Array)
        c.each do |b|
          next unless b.is_a?(Hash)
          if b["type"] == "tool_result"
            segs.last << [:result, names[b["tool_use_id"]] || "other tools", text(b["content"])]
          else
            segs.last << [:prompt, b["text"].to_s]
          end
        end
      else
        segs.last << [:prompt, c.to_s]
      end
    elsif j["type"] == "assistant"
      segs.last << [:call, ""] if m["usage"] && ids.add?(m["id"])
      Array(m["content"]).each do |b|
        next unless b.is_a?(Hash)
        case b["type"]
        when "text" then segs.last << [:out, b["text"].to_s]
        when "tool_use"
          names[b["id"]] = kind(b)
          segs.last << [:out, JSON.generate(b["input"])]
        end
      end
    end
  end
  segs.each do |seg|
    price(seg).each do |k, total, used, any|
      a = all[k]
      a[0] += total
      a[1] += total unless any
      a[2] += total - used if any
    end
  end
end

sum = all.values.sum { _1[0] }
printf "%-20s %7s %14s %16s\n", "", "share", "never used", "unused lines"
all.sort_by { -_2[0] }.each do |k, (t, never, lines)|
  printf "%-20s %6.1f%% %13.0f%% %15.0f%%\n", k, 100 * t / sum, 100 * never / t, 100 * lines / t
end
n = all.values.sum { _1[1] }
u = all.values.sum { _1[2] }
printf "all tool results: never used %.0f%%, unused lines of used results %.0f%%, together %.0f%% (by what they cost)\n",
       100 * n / sum, 100 * u / sum, 100 * (n + u) / sum
