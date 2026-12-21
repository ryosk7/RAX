# The late map (docs/design/ruby-behind.md 7), for arm L of run.rb: a PostToolUse hook that counts the agent's reads
# and searches (Read, Grep, Glob, and Bash cat/sed -n/head/tail/nl/wc/grep/rg/find) and, at the third, adds the map of
# the project's Ruby code (map.rb, the Rax::Map of commit 742c72a) once. A session that finishes before that gets
# nothing.
#   ruby late_map.rb COUNTER_FILE   (hook input on stdin)
require "json"
require_relative "map"

AT = 3
LOOK = /\A\s*(cd \S+\s*(&&|;)\s*)?(cat|sed -n|head|tail|nl|wc|grep|rg|git grep|find)\b/
input = JSON.parse($stdin.read) rescue {}
tool = input["tool_name"].to_s
look = %w[Read Grep Glob].include?(tool) || (tool == "Bash" && input.dig("tool_input", "command").to_s.match?(LOOK))
exit 0 unless look

counter = ARGV.fetch(0)
n = (File.read(counter).to_i rescue 0) + 1
File.write(counter, n.to_s)
exit 0 unless n == AT

text = Rax::Map.text(input["cwd"].is_a?(String) ? input["cwd"] : Dir.pwd)
exit 0 if text.empty?

puts JSON.generate({ "hookSpecificOutput" => { "hookEventName" => "PostToolUse", "additionalContext" => text } })
