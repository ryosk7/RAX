# Two upper bounds from the transcripts, to judge two designs before building either. Reads only.
#
# recur: a call that only acts the way an earlier call of the same project already did (the same command, or the
#        same shape with paths, numbers and quoted text abstracted). If the first one had been kept as a program,
#        Ruby could have run the later one with no model call: its input tokens are the bound.
# unused: the lines of a tool result, re-read until the next compaction, that nothing later in the context mentions (no path or identifier of 8+
#        characters from the line appears in the model's later text or tool inputs). Had code filtered them in a REPL,
#        as Recursive Language Models keep the data in a variable, they would not have been read again.
require "json"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))
BPT = 3.5

def action(name, input)
  case name
  when "Bash" then input["command"].to_s.strip
  when "Read" then "Read #{input['file_path']} #{input['offset']} #{input['limit']}"
  when "Grep", "Glob" then "#{name} #{input['pattern']} #{input['path']} #{input['glob']}"
  else "#{name} #{input.to_json}"
  end
end

def shape(text)
  text.gsub(/'[^']*'|"[^"]*"/, "S").gsub(%r{[\w.~-]*/[\w./-]+}, "P").gsub(/\d+/, "N").gsub(/\s+/, " ")[0, 200]
end

LOOK = %w[Read Grep Glob].freeze
WORD = %r{[A-Za-z_][\w./-]{7,}}

input_total = 0
recur_exact = 0
recur_shape = 0
recur_shape3 = 0
unused_tokens = 0
result_tokens = 0
Dir.glob("#{ROOT}/#{ENV.fetch('PROJ', '*')}").each do |project|
  files = Dir.glob("#{project}/**/*.jsonl").sort_by { File.mtime(_1) }
  seen_exact = Hash.new(0)
  seen_shape = Hash.new(0)
  files.each do |path|
    calls = {}  # id -> [tokens, actions]
    order = []
    results = [] # [call index when added, lines]
    later_text = [] # per call: what the model wrote in it
    uses = {}
    segment = 0
    segs = []
    File.foreach(path) do |line|
      next unless line.include?('"type":"assistant"') || line.include?('"type":"user"') || line.include?("compact_boundary")

      j = JSON.parse(line) rescue next
      content = j.dig("message", "content")
      segment += 1 if j["type"] == "system" && j["subtype"] == "compact_boundary"
      if j["type"] == "assistant"
        id = j.dig("message", "id")
        u = j.dig("message", "usage")
        next unless id && u

        unless calls[id]
          calls[id] = [u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i, []]
          order << id
          segs << segment
          later_text << +""
        end
        Array(content).each do |c|
          next unless c.is_a?(Hash)

          if c["type"] == "tool_use"
            calls[id][1] << [c["name"], action(c["name"], c["input"] || {})]
            uses[c["id"]] = c["name"]
            later_text[-1] << c["input"].to_json
          elsif c["type"] == "text"
            later_text[-1] << c["text"].to_s
          end
        end
      elsif j["type"] == "user" && content.is_a?(Array)
        content.each do |c|
          next unless c.is_a?(Hash) && c["type"] == "tool_result"

          shown = c["content"]
          shown = shown.map { _1.is_a?(Hash) ? _1["text"].to_s : _1.to_s }.join if shown.is_a?(Array)
          results << [order.size, shown.to_s.lines]
        end
      end
    end
    order.each do |id|
      tokens, acts = calls[id]
      input_total += tokens
      next if acts.empty?

      exact = acts.all? { seen_exact[_1[1]].positive? }
      shaped = acts.all? { seen_shape[shape(_1[1])].positive? }
      shaped3 = acts.all? { seen_shape[shape(_1[1])] >= 3 }
      recur_exact += tokens if exact
      recur_shape += tokens if shaped
      recur_shape3 += tokens if shaped3
      acts.each { seen_exact[_1[1]] += 1; seen_shape[shape(_1[1])] += 1 }
    end
    # A result line is used if one of its words shows up in anything the model wrote after it.
    after = Array.new(order.size + 1, "")
    (order.size - 1).downto(0) { |i| after[i] = later_text[i] + after[i + 1] } if order.size < 3000
    results.each do |at, lines|
      next if at >= order.size || order.size >= 3000

      rest = after[at]
      later_calls = (at...order.size).count { segs[_1] == segs[at] }
      lines.each do |l|
        t = l.bytesize / BPT * later_calls
        result_tokens += t
        words = l.scan(WORD).uniq
        unused_tokens += t unless words.any? { rest.include?(_1) }
      end
    end
  end
end

pct = ->(x) { format("%.1f%%", 100.0 * x / input_total) }
puts "input #{input_total}"
puts "recur: calls repeating an earlier one exactly #{pct.(recur_exact)}, by shape #{pct.(recur_shape)}, " \
     "by a shape seen 3+ times #{pct.(recur_shape3)}"
puts "unused: tool-result lines re-read #{pct.(result_tokens)}, of which never mentioned later #{pct.(unused_tokens)} " \
     "(#{(100.0 * unused_tokens / result_tokens).round(1)}% of result lines)"
