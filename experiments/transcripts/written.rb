# How much of the code agents write was already in what they had read or in the text they replaced. Reads only.
require "json"; require "set"
seen_total = 0; lines_total = 0; bytes_total = 0; bytes_seen = 0
Dir.glob(File.expand_path("~/.claude/projects/#{ENV.fetch('PROJ','*')}/**/*.jsonl")).each do |f|
  seen = Set.new
  File.foreach(f) do |l|
    j = JSON.parse(l) rescue next
    case j["type"]
    when "user"
      Array(j.dig("message","content")).each do |r|
        next unless r.is_a?(Hash) && r["type"] == "tool_result"
        t = r["content"].is_a?(Array) ? r["content"].map { _1.is_a?(Hash) ? _1["text"].to_s : "" }.join : r["content"].to_s
        t.each_line { |x| x = x.sub(/\A\s*\d+[\t→]/, "").strip; seen << x if x.size > 8 }
      end
    when "assistant"
      Array(j.dig("message","content")).each do |c|
        next unless c.is_a?(Hash) && c["type"] == "tool_use" && %w[Write Edit MultiEdit].include?(c["name"])
        i = c["input"] || {}
        text = [i["content"], i["new_string"], *Array(i["edits"]).map { _1["new_string"] }].compact.join("\n")
        old = [i["old_string"], *Array(i["edits"]).map { _1["old_string"] }].compact.join("\n").each_line.map(&:strip).to_set
        text.each_line do |x|
          s = x.strip; next if s.size <= 8
          lines_total += 1; bytes_total += x.bytesize
          if seen.include?(s) || old.include?(s) then seen_total += 1; bytes_seen += x.bytesize end
        end
      end
    end
  end
end
printf "written lines %d; already in what the agent had read or in the replaced text: %.0f%% of lines, %.0f%% of bytes\n", lines_total, 100.0*seen_total/lines_total, 100.0*bytes_seen/bytes_total
