# frozen_string_literal: true

# Tasks with the shape of the mechanical chains in the transcripts (docs/design/ruby-behind.md 14,
# experiments/transcripts/chains.json): each asks for one to four facts about the project at commit a74e84e (without
# test/core/recovery_test.rb), each fact one to two lookups for an agent: where a method is defined and its
# parameters, every call site of a method, a constant's value, how many tests a file has, and what running a test
# file reports. The facts and their answers are computed here, from Prism and one run of each test file, with a fixed
# seed; the answer is checked key by key.
require "json"
require "prism"
require "open3"

module Chains
  SEED = 3
  COUNT = 16
  # Facts per task, drawn so that a default agent's chain lengths follow the transcripts' (median 2, 90th 5).
  FACTS = [1, 1, 1, 2, 2, 2, 2, 3, 3, 4].freeze
  # The tool mix of the chains: reads and searches 57%, commands, tests, scripts and git 43%; here 6 of 9 facts are
  # lookups and 3 of 9 a command run.
  KINDS = [:defined, :defined, :callers, :callers, :constant, :tests, :run, :run, :run].freeze

  module_function

  def nodes(root)
    out = []
    queue = [root]
    until queue.empty?
      n = queue.shift
      out << n
      queue.concat(n.compact_child_nodes)
    end
    out
  end

  # Prism facts over core/lib and test/core of dir.
  def index(dir)
    lib = Dir.glob("core/lib/**/*.rb", base: dir).sort
    defs = Hash.new { |h, k| h[k] = [] }
    calls = Hash.new { |h, k| h[k] = [] }
    consts = []
    lib.each do |f|
      tree = Prism.parse_file(File.join(dir, f)).value
      nodes(tree).each do |n|
        case n
        when Prism::DefNode then defs[n.name.to_s] << [f, n.location.start_line, n.parameters&.requireds&.size.to_i]
        when Prism::CallNode then calls[n.name.to_s] << "#{f}:#{n.location.start_line}"
        when Prism::ConstantWriteNode
          consts << [f, n.name.to_s, n.value.slice] if n.value.is_a?(Prism::IntegerNode) || n.value.is_a?(Prism::StringNode)
        end
      end
    end
    tests = Dir.glob("test/core/*_test.rb", base: dir).sort.to_h { [_1, File.read(File.join(dir, _1)).scan(/^\s*def test_/).size] }
    { defs:, calls: calls.transform_values(&:uniq), consts: consts.uniq { _1[1] }.select { |_, c, _| consts.count { _1[1] == c } == 1 },
      tests: }
  end

  def runs(dir, file, ruby)
    out, = Open3.capture2e(ruby, "-W0", "-Itest", "-Icore/lib", file, chdir: dir)
    out[/^(\d+) runs, /, 1]
  end

  def fact(kind, ix, rng, dir, ruby, used)
    case kind
    when :defined
      name, ((f, line, req)) = ix[:defs].select { |n, d| d.size == 1 && n.size > 5 && !used.include?(n) }.to_a.sample(random: rng)
      used << name
      ["Where is the method `#{name}` defined (\"path:line\", the line of its `def`) and how many required " \
       "positional parameters does it take? Answer as [\"path:line\", count].", [ "#{f}:#{line}", req ]]
    when :callers
      name, = ix[:defs].select { |n, d| d.size == 1 && (1..4).cover?(ix[:calls].fetch(n, []).size) && n.size > 5 && !used.include?(n) }.to_a.sample(random: rng)
      used << name
      ["List every call site of a method named `#{name}` in core/lib, as \"path:line\" strings, sorted. Answer as " \
       "an array.", ix[:calls][name].sort]
    when :constant
      f, c, v = ix[:consts].reject { used.include?(_1[1]) }.sample(random: rng)
      used << c
      ["What is the value of the constant `#{c}` (defined in #{f})? Answer as its Ruby literal in a string, " \
       "exactly as written.", v]
    when :tests
      f, n = ix[:tests].reject { used.include?(_1[0]) }.to_a.sample(random: rng)
      used << f
      ["How many test methods (`def test_...`) does #{f} define? Answer as a number.", n]
    when :run
      f, = ix[:tests].reject { used.include?("run #{_1[0]}") }.to_a.sample(random: rng)
      used << "run #{f}"
      ["Run `ruby -W0 -Itest -Icore/lib #{f}`. How many runs does its summary line report? Answer as a number.",
       runs(dir, f, ruby).to_i]
    end
  end

  # [{ "id", "prompt", "answers" => { "q1" => value } }], deterministic for SEED.
  def tasks(dir, ruby)
    rng = Random.new(SEED)
    ix = index(dir)
    used = []
    sizes = Array.new(COUNT) { FACTS.sample(random: rng) }
    kinds = KINDS.cycle.first(sizes.sum).shuffle(random: rng) # the mix by quota, not by chance
    sizes.each_with_index.map do |k, i|
      facts = kinds.shift(k).map { fact(_1, ix, rng, dir, ruby, used) }
      questions = facts.each_with_index.map { |(q, _), j| "q#{j + 1}: #{q}" }.join("\n")
      { "id" => format("c%02d", i + 1), "facts" => k,
        "prompt" => "Answer these questions about this project.\n#{questions}\n\nReply with only one JSON object whose " \
                    "keys are #{(1..k).map { "\"q#{_1}\"" }.join(', ')}. Do not change any file.",
        "answers" => facts.each_with_index.to_h { |(_, a), j| ["q#{j + 1}", a] } }
    end
  end

  def check(task, reply)
    json = reply.to_s[/\{.*\}/m]
    got = (JSON.parse(json) rescue nil)
    return [false, "no JSON object"] unless got.is_a?(Hash)

    wrong = task["answers"].reject { |k, v| norm(got[k]) == norm(v) }.keys
    [wrong.empty?, wrong.empty? ? "" : "wrong: #{wrong.join(', ')}"]
  end

  def norm(v)
    case v
    when Array then v.all?(String) && v.size > 1 && v.all? { _1.include?(":") } ? v.map(&:strip).sort : v.map { norm(_1) }
    when String then v.strip.match?(/\A\d+\z/) ? v.strip.to_i : v.strip
    else v
    end
  end
end
