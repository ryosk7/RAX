# Puts the flipped comparisons of Chains.review_tasks into the grown sessions' projects, or takes them out again
# (docs/design/ruby-behind.md 25). The tasks are written to results/review-tasks.json for the forks to read.
#   ruby experiments/sessions/review.rb apply|restore
require "json"
require_relative "run"

path = File.join(Sessions::RESULTS, "review-tasks.json")
dirs = Dir[File.join(Sessions::RESULTS, "warm-*.json")].map { JSON.parse(File.read(_1))["dir"] }.uniq
case ARGV[0]
when "apply"
  abort "already applied" if File.exist?(path)
  tasks = Chains.review_tasks(dirs.first)
  dirs.each { abort "tasks differ in #{_1}" unless Chains.review_tasks(_1).map { |t| t["offset"] } == tasks.map { |t| t["offset"] } }
  File.write(path, JSON.pretty_generate(tasks))
  dirs.each { Chains.review_apply(_1, tasks) }
when "restore"
  tasks = JSON.parse(File.read(path))
  dirs.each { Chains.review_restore(_1, tasks) }
  File.rename(path, path.sub(/\.json\z/, "-done.json"))
else abort "usage: review.rb apply|restore"
end
puts "#{ARGV[0]}: #{dirs.size} projects"
