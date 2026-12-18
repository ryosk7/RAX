# frozen_string_literal: true

# Worst-case snippets per RAX Script budget (design 5.6, core/S5 acceptance
# 3): each must stop at its cap; the wall time and peak memory growth are
# printed so the person can set the wall-time backstop. Run with
#   ruby -Icore/lib bench/script_budgets.rb
require "rax/script"

CASES = {
  "steps: empty loop" => "while true; end",
  "steps: arithmetic loop" => "x = 0; while true; x = x + 1; end",
  "steps: block iteration" => "(1..).each { |x| x }",
  "steps: nested iterators" => "(1..).each { |x| (1..1000).map { |y| y * x } }",
  "int bits: squaring" => "x = 3; while true; x = x * x; end",
  "int bits: power" => "x = 3 ** 2000; while true; x = x * 3 ** 2000; end",
  "string bytes: doubling" => 's = "x"; while true; s = s + s; end',
  "alloc: copies of a big string" => 's = "x" * 1_000_000; a = []; while true; a << s * 1; end',
  "alloc: arrays" => "a = []; while true; a << ([1] * 50_000); end",
  "collection: push loop" => "a = []; while true; a << 1; end",
  "value nodes: shared nesting compare" => "a = [1]; b = [1]; 40.times { a = [a, a]; b = [b, b] }; a == b",
  "value nodes: sort of nested" => "a = [[1] * 1000] * 1000; a.sort",
  "format: wide" => 'x = 0; while true; s = format("%900000d", x); x += 1; end',
  "regexp: scan big string" => 's = "ab" * 500_000; while true; s.scan(/a|b/).length; end',
  "gsub: big replacement" => 's = "a" * 1000; t = "b" * 900; while true; s.gsub(/a/, t); end',
  "inspect: big nested value" => 'a = ["x" * 1000] * 1000; while true; a.inspect; end',
  "join: big" => 'a = ["x" * 1000] * 1000; while true; a.join(","); end',
  "sort_by: big" => "a = (1..100_000).to_a; while true; a.sort_by { |x| -x }; end",
}.freeze

def rss_kb
  File.read("/proc/self/status")[/VmRSS:\s+(\d+)/, 1].to_i
end

puts format("%-40s %-8s %10s %9s %10s  %s", "case", "status", "steps", "ms", "RSS +MB", "stopped by")
CASES.each do |name, source|
  GC.start
  before = rss_kb
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  outcome = Fiber.new { Rax::Script.run(source) }.resume
  ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
  reason = outcome.error.to_s.lines.first.to_s.sub(/\Asnippet:\d+: /, "").strip[0, 70]
  puts format("%-40s %-8s %10d %9.1f %10.1f  %s", name, outcome.status, outcome.steps, ms, (rss_kb - before) / 1024.0, reason)
end
