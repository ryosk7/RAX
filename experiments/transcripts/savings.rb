# Replays Claude Code transcripts and estimates the input tokens three RAX designs would save. Reads only.
#  reread:   a Read of the same file and range again in the same context: unchanged since -> nothing to send,
#            changed only by Edit -> the edits' new text; touched by Bash or Write in between -> no saving.
#  repeat:   lines (30+ bytes) of a Bash command that an earlier command in the same context already sent.
#  targeted: a whole-file Read of a file later edited: only the method around the edit (Ruby) or the 60 lines
#            around it are needed (optimistic; reads with no later edit are not estimated).
# Every saved byte counts once per later model call in the same context (until a compaction).
require "json"
require "prism"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))
BPT = 3.5

def text_of(content)
  content.is_a?(Array) ? content.map { _1.is_a?(Hash) ? _1["text"].to_s : _1.to_s }.join : content.to_s
end

def needed_bytes(shown, old, path_rb)
  src = shown.lines.map { _1.sub(/\A\s*\d+\t/, "") }.join
  at = src.index(old.to_s.lines.first.to_s.strip) or return nil
  best = nil
  stack = path_rb ? [Prism.parse(src).value] : []
  while (n = stack.pop)
    if n.is_a?(Prism::DefNode) && n.location.start_offset <= at && at < n.location.end_offset
      best = n if best.nil? || n.location.length < best.location.length
    end
    stack.concat(n.compact_child_nodes)
  end
  return best.location.length if best

  line = src[0, at].count("\n")
  src.lines[[line - 30, 0].max, 60].join.bytesize
end

totals = Hash.new(0)
Dir.glob("#{ROOT}/#{ENV.fetch('PROJ', '*')}/**/*.jsonl").each do |path|
  events = []
  File.foreach(path) do |line|
    next unless line.include?('"type":"assistant"') || line.include?('"type":"user"') || line.include?("compact_boundary")

    events << (JSON.parse(line) rescue next)
  end
  # Model calls in order, with their segment, to count later calls.
  calls = []
  seen = {}
  segment = 0
  marks = [] # [kind, bytes, calls so far, segment]
  uses = {}
  reads = {}       # [path, offset, limit] -> state since the last read: :clean, edit bytes, or :dirty
  last_read = {}   # path -> [shown, whole?]
  sent_lines = {}
  events.each do |j|
    if j["type"] == "system" && j["subtype"] == "compact_boundary"
      segment += 1
      reads.clear
      last_read.clear
      sent_lines.clear
      next
    end
    content = j.dig("message", "content")
    if j["type"] == "assistant"
      id = j.dig("message", "id")
      if id && !seen[id] && j.dig("message", "usage")
        seen[id] = true
        calls << segment
      end
      Array(content).each do |c|
        next unless c.is_a?(Hash) && c["type"] == "tool_use"

        input = c["input"] || {}
        uses[c["id"]] = [c["name"], input]
        file = input["file_path"]
        case c["name"]
        when "Edit"
          reads.each_key { |k| reads[k] = (reads[k] == :dirty ? :dirty : reads[k] + input["new_string"].to_s.bytesize) if k[0] == file }
          if (r = last_read[file]) && r[1]
            need = needed_bytes(r[0], input["old_string"], file.to_s.end_with?(".rb"))
            marks << [:targeted, r[0].bytesize - need, r[2], segment] if need
            last_read.delete(file)
          end
        when "Write"
          reads.each_key { |k| reads[k] = :dirty if k[0] == file }
        when "Bash"
          cmd = input["command"].to_s
          reads.each_key { |k| reads[k] = :dirty if cmd.include?(File.basename(k[0])) }
          repeated = cmd.lines.select { |l| l.strip.bytesize >= 30 && sent_lines[l.strip] }.sum { _1.strip.bytesize }
          marks << [cmd.match?(/\brax ruby\b/) ? :repeat_rax : :repeat_other, repeated, calls.size, segment] if repeated.positive?
          cmd.lines.each { |l| sent_lines[l.strip] = true if l.strip.bytesize >= 30 }
        end
      end
    elsif j["type"] == "user" && content.is_a?(Array)
      content.each do |c|
        next unless c.is_a?(Hash) && c["type"] == "tool_result"

        name, input = uses[c["tool_use_id"]]
        next unless name == "Read"

        shown = text_of(c["content"])
        key = [input["file_path"], input["offset"], input["limit"]]
        if reads.key?(key)
          state = reads[key]
          saved = state == :dirty ? 0 : shown.bytesize - state
          marks << [:reread, [saved, 0].max, calls.size, segment]
        end
        reads[key] = 0
        whole = input["offset"].nil? && input["limit"].nil?
        last_read[input["file_path"]] = [shown, whole, calls.size]
      end
    end
  end
  calls_by_seg = calls.each_with_index.group_by(&:first).transform_values { |v| v.map(&:last) }
  marks.each do |kind, bytes, at, seg|
    later = calls_by_seg.fetch(seg, []).count { _1 >= at }
    totals[kind] += bytes / BPT * later
    totals["#{kind}_n"] += 1
  end
end

# INPUT: the input tokens of the same transcripts, as tally.rb prints them.
input = Integer(ENV.fetch("INPUT"))
%i[reread repeat_rax repeat_other targeted].each do |k|
  printf "%-13s n=%5d  saved %12d tokens  %5.2f%% of input\n", k, totals["#{k}_n"], totals[k], 100.0 * totals[k] / input
end
