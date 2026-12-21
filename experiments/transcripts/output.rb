# Where the output tokens go: what each model call answered and what it did, by output tokens. Reads only.
require "json"
def cat(name, input)
  return "search" if %w[Grep Glob LS].include?(name)
  return "read" if name == "Read"
  return "write" if %w[Write Edit MultiEdit NotebookEdit].include?(name)
  return "agent" if %w[Task Agent].include?(name)
  return "other" unless name == "Bash"
  cmd = input["command"].to_s.sub(/\A\s*cd [^&;]+(&&|;)\s*/, "")
  return "test" if cmd.match?(/\b(make|rake|rspec|pytest|minitest|go test|cargo test|npm (run )?test)\b|_test\.rb|-Itest/)
  return "search" if cmd.match?(/\A(rg|grep|find|ls|wc|tree|git (status|log|show|diff|grep|ls-files))\b/)
  return "read" if cmd.match?(/\A(cat|sed -n|head|tail|nl)\b/)
  return "write" if cmd.match?(/<<|sed -i|File\.write|python3? -/)
  "bash"
end
by_trigger = Hash.new(0); by_action = Hash.new(0); fail_out = 0; total = 0
Dir.glob(File.expand_path("~/.claude/projects/#{ENV.fetch('PROJ','*')}/**/*.jsonl")).each do |f|
  uses = {}; msgs = {}; order = []; trigger = "prompt"; failed = false
  File.foreach(f) do |l|
    j = JSON.parse(l) rescue next
    case j["type"]
    when "user"
      c = j.dig("message", "content")
      if c.is_a?(String) || Array(c).any? { _1.is_a?(Hash) && _1["type"] == "text" }
        trigger = "prompt"; failed = false
      end
      Array(c).each do |r|
        next unless r.is_a?(Hash) && r["type"] == "tool_result"
        trigger = uses[r["tool_use_id"]] || "other"
        failed = r["is_error"] == true || (trigger == "test" && r["content"].to_s.match?(/[1-9]\d* (failures|errors)|Error|FAIL/))
      end
    when "assistant"
      m = j["message"] || {}; id = m["id"]
      unless msgs[id]
        msgs[id] = { trigger: failed && trigger != "prompt" ? "#{trigger} (failed)" : trigger, actions: [], out: 0 }
        order << id
      end
      Array(m["content"]).each { |c| if c.is_a?(Hash) && c["type"] == "tool_use" then uses[c["id"]] = cat(c["name"], c["input"] || {}); msgs[id][:actions] << uses[c["id"]] end }
      msgs[id][:out] = m.dig("usage", "output_tokens").to_i if m["usage"]
    end
  end
  msgs.each_value do |m|
    total += m[:out]
    by_trigger[m[:trigger]] += m[:out]
    by_action[m[:actions].empty? ? "reply (no tool)" : m[:actions].uniq.sort.join("+")] += m[:out]
  end
end
pc = ->(h) { h.sort_by { -_2 }.first(12).map { |k, v| format("  %-28s %5.1f%%", k, 100.0 * v / total) } }
puts "output tokens #{total}", "after what (the content the call answered):", pc.(by_trigger), "doing what (the tools the call used):", pc.(by_action)
