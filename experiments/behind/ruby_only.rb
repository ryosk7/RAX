# Arm F of run.rb (docs/design/ruby-behind.md 10): a PreToolUse hook that refuses reading, searching and editing the
# project's Ruby files with Claude Code's own tools or the shell, and points to `rax ruby`. Running the tests and
# everything else stay as they are. Each refusal is logged to the file given.
#   ruby ruby_only.rb LOG   (hook input on stdin)
require "json"

input = JSON.parse($stdin.read) rescue {}
tool = input["tool_name"].to_s
i = input["tool_input"].is_a?(Hash) ? input["tool_input"] : {}
rb = ->(s) { s.to_s.match?(/\.rb\b|core\/lib|\btest\//) }
refuse =
  case tool
  when "Read", "Edit", "MultiEdit", "Write" then i["file_path"].to_s.end_with?(".rb")
  when "Grep", "Glob" then i["glob"].to_s.include?("rb") || i["type"] == "ruby" || rb.(i["path"]) || rb.(i["pattern"]) || i["path"].nil?
  when "Bash"
    cmd = i["command"].to_s
    !cmd.match?(/\A\s*(make|ruby|bundle|rake|git (status|log|diff|show))\b/) &&
      cmd.match?(/\b(cat|sed|grep|rg|head|tail|awk|nl|less|more|find|perl|python3?|wc|cut)\b/) && rb.(cmd)
  else false
  end
exit 0 unless refuse

File.open(ARGV.fetch(0), "a") { _1.puts(JSON.generate("tool" => tool, "input" => i.to_s[0, 200])) }
puts JSON.generate({ "hookSpecificOutput" => { "hookEventName" => "PreToolUse", "permissionDecision" => "deny",
  "permissionDecisionReason" => "In this project the Ruby code is read, searched and edited in `rax ruby`, not with " \
    "#{tool}: for example `rax ruby -e 'puts Code.defs(:name)'`, `Code.calls(:name)`, " \
    "`puts File.readlines(\"core/lib/x.rb\")[10..40].join`, or File.write for an edit. Tests run in the shell as before." } })
