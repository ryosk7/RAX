# frozen_string_literal: true

# A stand-in for `claude -p` in stream-json mode, for tests: it never calls a model. It answers each user line with the
# next reply from FAKE_CLAUDE_REPLIES (a JSON array), logs what it received to FAKE_CLAUDE_LOG, and checks that it was
# started as a model only.
require "json"

args = ARGV.dup
abort "not started without tools" unless args.each_cons(2).include?(["--tools", ""])
abort "not started with stream-json input" unless args.each_cons(2).include?(["--input-format", "stream-json"])
replies = JSON.parse(ENV.fetch("FAKE_CLAUDE_REPLIES"))
log = ENV.fetch("FAKE_CLAUDE_LOG")
system_prompt = args[args.index("--system-prompt") + 1]
File.write(log, JSON.generate("system" => system_prompt, "cwd" => Dir.pwd) + "\n")
$stdout.sync = true
puts JSON.generate("type" => "system", "subtype" => "init", "tools" => [], "mcp_servers" => [])
cost = 0.0
$stdin.each_line do |line|
  tree = JSON.parse(line)
  File.write(log, JSON.generate(tree) + "\n", mode: "a")
  reply = replies.shift or abort "no more replies"
  cost += 0.01
  puts JSON.generate("type" => "assistant", "message" => { "content" => [{ "type" => "text", "text" => reply }] })
  puts JSON.generate("type" => "result", "subtype" => "success", "is_error" => false, "result" => reply,
                     "total_cost_usd" => cost,
                     "usage" => { "input_tokens" => 3, "cache_creation_input_tokens" => 100,
                                  "cache_read_input_tokens" => 500, "output_tokens" => 20 })
end
