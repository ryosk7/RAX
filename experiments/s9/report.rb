# frozen_string_literal: true

# Prints a Markdown table comparing result files: ruby report.rb results/a.jsonl results/b.jsonl ...
require "json"

runs = ARGV.map { |path| [File.basename(path, ".jsonl"), File.readlines(path).map { |l| JSON.parse(l) }] }
puts "| task | #{runs.map { |name, _| "#{name} ok / calls / in / out" }.join(" | ")} |"
puts "|---|#{runs.map { "---" }.join("|")}|"
tasks = runs.flat_map { |_, rows| rows.map { |r| r["task"] } }.uniq
tasks.each do |task|
  cells = runs.map do |_, rows|
    r = rows.find { |row| row["task"] == task }
    r ? "#{r["success"] ? "yes" : "no"} / #{r["model_calls"]} / #{r["input"]} / #{r["output"]}" : "-"
  end
  puts "| #{task} | #{cells.join(" | ")} |"
end
totals = runs.map do |_, rows|
  "#{rows.count { |r| r["success"] }}/#{rows.length} / #{rows.sum { |r| r["model_calls"] }} / " \
    "#{rows.sum { |r| r["input"] }} / #{rows.sum { |r| r["output"] }}"
end
puts "| total | #{totals.join(" | ")} |"
runs.each do |name, rows|
  statuses = rows.flat_map { |r| r["statuses"] || [] }.tally
  puts "\n#{name}: turn statuses #{statuses}, outward #{rows.sum { |r| r["outward"] }}, " \
       "divergences #{rows.sum { |r| r["divergences"].to_i }}, cached input #{rows.sum { |r| r["cached_input"] }}, " \
       "seconds #{rows.sum { |r| r["seconds"] }}"
  rows.reject { |r| r["success"] }.each { |r| puts "  failed #{r["task"]} (#{r["stop"]}): #{r["failed_checks"].join("; ")[0, 300]}" }
end
