# Test-run tasks (docs/design/ruby-behind.md 26), made in a project with the review flips in (review.rb apply): each
# names nine files of test/core, three or more of them failing, and asks for the failing or erroring tests per file
# and the names of those in one file. The answers come from running each file here with the stock Ruby; the tasks are
# written to results/test-tasks.json for the forks to read.
#   ruby experiments/sessions/test_tasks.rb
require "json"
require "open3"
require_relative "run"

SEED = 10
dir = JSON.parse(File.read(File.join(Sessions::RESULTS, "warm-h100.json")))["dir"]
failing = Dir.glob("test/core/*_test.rb", base: dir).sort.to_h do |f|
  out, = Open3.capture2e(ChainsRun::STOCK_RUBY, "-W0", "-Itest", "-Icore/lib", f, chdir: dir)
  [f, out.scan(/^ *\d+\) (?:Failure|Error):\n\S+#(test_\w+)/).flatten.sort]
end
rng = Random.new(SEED)
bad, good = failing.keys.partition { failing[_1].any? }
tasks = Array.new(6) do |i|
  files = (bad.sample(rng.rand(3..5), random: rng) + good.sample(9, random: rng)).first(9).sort
  one = files.select { failing[_1].any? }.sample(random: rng)
  { "id" => format("t%02d", i + 1),
    "prompt" => "Some tests in this project fail. Run the tests in these files (each runs with " \
                "`ruby -W0 -Itest -Icore/lib FILE`):\n#{files.join("\n")}\n\n" \
                "q1: for each of these files, the number of tests that fail or error (0 if none).\n" \
                "q2: the names of the failing or erroring tests in #{one}, sorted alphabetically.\n\n" \
                "Reply with only one JSON object whose keys are \"q1\" (an object from file to number) and \"q2\" " \
                "(an array of test method names). Do not change any file.",
    "answers" => { "q1" => files.to_h { [_1, failing[_1].size] }, "q2" => failing[one] } }
end
File.write(File.join(Sessions::RESULTS, "test-tasks.json"), JSON.pretty_generate(tasks))
tasks.each { puts "#{_1['id']}: #{_1['answers']['q1'].values.sum} failing in 9 files, q2 #{_1['answers']['q2'].size} names" }
