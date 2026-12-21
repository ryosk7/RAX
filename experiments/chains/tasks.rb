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

# Tasks where the facts are a step toward an edit (docs/design/ruby-behind.md 16), made the same way: each has one to
# three parts drawn by quota from three kinds, checked on the files after the run.
#   annotate  count the call sites of a method in core/lib and put "# callers: N" on the line above its def
#   rename    rename a method at its definition and every call in core/lib and test/
#   counts    write core/lib/rax/test_counts.rb with Rax::TEST_COUNTS, a Hash of test files to their test counts or
#             to the runs that running them reports
module Chains
  EDIT_SEED = 4
  EDIT_KINDS = %i[annotate rename counts].freeze
  PARTS = [1, 1, 2, 2, 2, 3].freeze

  module_function

  def edit_tasks(dir, ruby)
    rng = Random.new(EDIT_SEED)
    ix = index(dir)
    used = []
    sizes = Array.new(COUNT) { PARTS.sample(random: rng) }
    kinds = EDIT_KINDS.cycle.first(sizes.sum).shuffle(random: rng)
    sizes.each_with_index.map do |k, i|
      parts = kinds.shift(k).uniq.map { edit_part(_1, ix, rng, dir, ruby, used) }
      { "id" => format("e%02d", i + 1), "facts" => parts.size, "edit" => true, "parts" => parts.map(&:last),
        "prompt" => "Make these changes in this project.\n" +
                    parts.each_with_index.map { |(q, _), j| "#{j + 1}. #{q}" }.join("\n") +
                    "\n\nChange nothing else. When done, reply in one line with what you changed." }
    end
  end

  def pick_method(ix, rng, used, tests_ok:)
    name, ((f, line, _)) = ix[:defs].select do |n, d|
      d.size == 1 && n.size > 5 && n.match?(/\A[a-z_]+\z/) && (1..4).cover?(ix[:calls].fetch(n, []).size) &&
        !used.include?(n) && (tests_ok || true)
    end.to_a.sample(random: rng)
    used << name
    [name, f, line]
  end

  def edit_part(kind, ix, rng, dir, ruby, used)
    case kind
    when :annotate
      name, f, line = pick_method(ix, rng, used, tests_ok: true)
      n = ix[:calls][name].size
      ["Count the call sites of the method `#{name}` in core/lib (calls by that name, any receiver) and put a comment " \
       "line `# callers: N` (N the count) on the line right above its `def`, indented like the `def`.",
       { "kind" => "annotate", "name" => name, "file" => f, "line" => line, "count" => n }]
    when :rename
      name, f, = pick_method(ix, rng, used, tests_ok: true)
      to = "#{name}_v2"
      ["Rename the method `#{name}` to `#{to}`: its definition and every call by that name in core/lib and test/.",
       { "kind" => "rename", "name" => name, "to" => to }]
    when :counts
      files = ix[:tests].keys.reject { used.include?(_1) }.sample(2, random: rng)
      used.concat(files)
      runs_file = files.last
      want = { files.first => ix[:tests][files.first], runs_file => runs(dir, runs_file, ruby).to_i }
      ["Create core/lib/rax/test_counts.rb defining `Rax::TEST_COUNTS`, a frozen Hash: \"#{files.first}\" => the " \
       "number of test methods (`def test_...`) it defines, and \"#{runs_file}\" => the number of runs reported " \
       "when you run `ruby -W0 -Itest -Icore/lib #{runs_file}`.", { "kind" => "counts", "want" => want }]
    end
  end

  # [ok, why] for an edit task, from the project after the run and a pristine copy.
  def check_edit(task, dir, pristine, ruby)
    allowed = []
    task["parts"].each do |p|
      case p["kind"]
      when "annotate"
        allowed << p["file"]
        renames = task["parts"].select { _1["kind"] == "rename" }
        got = File.readlines(File.join(dir, p["file"])).map { |l| renames.reduce(l) { |a, r| a.gsub(/\b#{r['to']}\b/, r["name"]) } }
        was = File.readlines(File.join(pristine, p["file"]))
        idx = got.index { _1.strip == "# callers: #{p['count']}" }
        return [false, "annotate #{p['name']}: no comment"] unless idx
        return [false, "annotate #{p['name']}: misplaced"] unless got[idx + 1].to_s.match?(/\A\s*def (self\.)?#{p['name']}\b/)
        return [false, "annotate #{p['name']}: other changes"] unless (got[0...idx] + got[(idx + 1)..]) == was
      when "rename"
        files = (Dir.glob("core/lib/**/*.rb", base: pristine) + Dir.glob("test/**/*.rb", base: pristine))
        old_n = 0
        files.each do |f|
          was = File.read(File.join(pristine, f))
          now = File.read(File.join(dir, f))
          cnt = nodes(Prism.parse(was).value).count { (_1.is_a?(Prism::DefNode) || _1.is_a?(Prism::CallNode)) && _1.name.to_s == p["name"] }
          old_n += cnt
          next if cnt.zero? && now == was

          allowed << f
          left = nodes(Prism.parse(now).value).count { (_1.is_a?(Prism::DefNode) || _1.is_a?(Prism::CallNode)) && _1.name.to_s == p["name"] }
          return [false, "rename #{p['name']}: #{f} still has it"] unless left.zero?
          notes = task["parts"].select { _1["kind"] == "annotate" && _1["file"] == f }.map { "# callers: #{_1['count']}" }
          back = now.gsub(/\b#{p['to']}\b/, p["name"]).lines.reject { notes.include?(_1.strip) }.join
          return [false, "rename #{p['name']}: #{f} changed otherwise"] unless back == was
        end
      when "counts"
        allowed << "core/lib/rax/test_counts.rb"
        path = File.join(dir, "core/lib/rax/test_counts.rb")
        return [false, "counts: no file"] unless File.file?(path)

        out, = Open3.capture2e(ruby, "-rjson", "-e", "load ARGV[0]; puts JSON.generate(Rax::TEST_COUNTS) if Rax::TEST_COUNTS.frozen?", path)
        got = (JSON.parse(out.lines.last.to_s) rescue nil)
        return [false, "counts: #{got.inspect}"] unless got == p["want"]
      end
    end
    changed = `git -C #{dir.dump} status --porcelain --untracked-files=all`.lines.map { _1[3..].strip }
    extra = changed - allowed.uniq
    extra.empty? ? [true, ""] : [false, "also changed: #{extra.first(3).join(', ')}"]
  end
end

# Tasks that must find something before they can look it up (docs/design/ruby-behind.md 19): each fact starts from an
# error message raised in core/lib; the method that raises it is known only from a search, then its def is read and
# the calls by its name are counted. One or two facts a task.
module Chains
  DISCOVERY_SEED = 6

  module_function

  # [[message, file, def line, required count, method name]] for raises of one literal message, unique in core/lib.
  def raises(dir)
    found = []
    Dir.glob("core/lib/**/*.rb", base: dir).sort.each do |f|
      walk = lambda do |node, d|
        d = node if node.is_a?(Prism::DefNode)
        if node.is_a?(Prism::CallNode) && node.name == :raise && d
          msg = node.arguments&.arguments&.find { _1.is_a?(Prism::StringNode) }
          found << [msg.unescaped, f, d.location.start_line, d.parameters&.requireds&.size.to_i, d.name.to_s] if msg
        end
        node.compact_child_nodes.each { walk.(_1, d) }
      end
      walk.(Prism.parse_file(File.join(dir, f)).value, nil)
    end
    found.select { |m, *| m.size >= 15 && found.count { _1[0] == m } == 1 }
  end

  def discovery_tasks(dir, sizes: [1, 2], seed: DISCOVERY_SEED, prefix: "d", exclude: [])
    rng = Random.new(seed)
    ix = index(dir)
    pool = raises(dir).select { |*, name| ix[:defs][name].size == 1 && (1..6).cover?(ix[:calls].fetch(name, []).size) }
                      .uniq { _1[4] }.reject { exclude.include?(_1[4]) } # one message per method, and few calls to count
                      .shuffle(random: rng)
    Array.new(6) do |i|
      facts = pool.shift(sizes.sample(random: rng)).map do |msg, f, line, req, name|
        ["Which method raises the error whose message is #{msg.inspect}? Answer as [\"path:line\" of its `def`, the " \
         "number of required positional parameters it takes, the number of call sites of a method by that name in " \
         "core/lib].", ["#{f}:#{line}", req, ix[:calls].fetch(name, []).size]]
      end
      { "id" => format("#{prefix}%02d", i + 1), "facts" => facts.size,
        "prompt" => "Answer these questions about this project.\n" +
                    facts.each_with_index.map { |(q, _), j| "q#{j + 1}: #{q}" }.join("\n") +
                    "\n\nReply with only one JSON object whose keys are #{(1..facts.size).map { "\"q#{_1}\"" }.join(', ')}. " \
                    "Do not change any file.",
        "answers" => facts.each_with_index.to_h { |(_, a), j| ["q#{j + 1}", a] } }
    end
  end
end

# Tasks that need a large file read (docs/design/ruby-behind.md 24): each names one of the six largest files of
# core/lib that have two fitting methods (unique names, 10 lines or more, two locals or more) and asks, for two of its methods, the def line, the required positional parameters and the local variables
# its body assigns (sorted). The prompt says to read the file, as people do.
module Chains
  READ_SEED = 8

  module_function

  def locals(def_node)
    names = []
    walk = lambda do |n|
      names << n.name.to_s if n.is_a?(Prism::LocalVariableWriteNode) || n.is_a?(Prism::LocalVariableTargetNode) ||
                              n.is_a?(Prism::LocalVariableOperatorWriteNode) || n.is_a?(Prism::LocalVariableOrWriteNode) ||
                              n.is_a?(Prism::LocalVariableAndWriteNode)
      n.compact_child_nodes.each { walk.(_1) unless n.is_a?(Prism::RescueNode) && _1.equal?(n.reference) }
    end
    def_node.body&.then(&walk)
    params = def_node.parameters ? Prism.parse("def x(#{def_node.parameters.slice}); end").value.statements.body[0]
                                        .parameters.compact_child_nodes.flat_map { Array(_1) }.filter_map { _1.respond_to?(:name) && _1.name&.to_s } : []
    (names.uniq - params).sort
  end

  def read_tasks(dir)
    rng = Random.new(READ_SEED)
    files = Dir.glob("core/lib/**/*.rb", base: dir).sort_by { -File.size(File.join(dir, _1)) }
    tasks = files.filter_map do |f|
      defs = []
      walk = ->(n) { defs << n if n.is_a?(Prism::DefNode); n.compact_child_nodes.each(&walk) }
      walk.(Prism.parse_file(File.join(dir, f)).value)
      names = defs.map(&:name).tally
      pick = defs.select { names[_1.name] == 1 && _1.location.end_line - _1.location.start_line >= 10 && locals(_1).size >= 2 }
                 .sample(2, random: rng)
      next if pick.size < 2

      facts = pick.map do |d|
        ["For the method `#{d.name}` defined in #{f}: [its def line number, the number of required positional " \
         "parameters it takes, the names of the local variables assigned in its body (not its parameters), sorted " \
         "alphabetically].", [d.location.start_line, d.parameters&.requireds&.size.to_i, locals(d)]]
      end
      { "facts" => facts.size,
        "prompt" => "Read #{f} and answer these questions about it.\n" +
                    facts.each_with_index.map { |(q, _), j| "q#{j + 1}: #{q}" }.join("\n") +
                    "\n\nReply with only one JSON object whose keys are #{(1..facts.size).map { "\"q#{_1}\"" }.join(', ')}. " \
                    "Do not change any file.",
        "answers" => facts.each_with_index.to_h { |(_, a), j| ["q#{j + 1}", a] } }
    end
    tasks.first(6).each_with_index.map { |t, i| { "id" => format("r%02d", i + 1) }.merge(t) }
  end
end

# Review tasks (docs/design/ruby-behind.md 25): in each of six large files of core/lib, one comparison inside a method
# is flipped (< and >=, > and <=, == and !=); the task names the file and asks for the line that is now wrong. The
# flip is put into the project's only commit, so neither git diff nor git log shows it; `review_apply` does that and
# returns the tasks, `review_restore` puts the files back.
module Chains
  REVIEW_SEED = 9
  FLIP = { "<" => ">=", ">=" => "<", ">" => "<=", "<=" => ">", "==" => "!=", "!=" => "==" }.freeze

  module_function

  def review_tasks(dir)
    rng = Random.new(REVIEW_SEED)
    files = Dir.glob("core/lib/**/*.rb", base: dir).select { File.size(File.join(dir, _1)) >= 8_000 }.sort_by { -File.size(File.join(dir, _1)) }
    files.first(6).each_with_index.map do |f, i|
      src = File.read(File.join(dir, f))
      found = []
      walk = lambda do |n, d|
        d = n if n.is_a?(Prism::DefNode)
        found << [n, d] if d && n.is_a?(Prism::CallNode) && FLIP.key?(n.name.to_s) && n.message_loc && n.arguments
        n.compact_child_nodes.each { walk.(_1, d) }
      end
      walk.(Prism.parse(src).value, nil)
      node, d = found.sample(random: rng)
      op = node.message_loc
      line = op.start_line
      { "id" => format("v%02d", i + 1), "file" => f, "offset" => op.start_offset, "from" => op.slice, "to" => FLIP[op.slice],
        "prompt" => "Review #{f}. One comparison in it was changed recently and is now wrong: an operator was " \
                    "replaced by its opposite. Find it.\n\nReply with only one JSON object: {\"line\": the line number " \
                    "of the wrong comparison, \"method\": the name of the method it is in}. Do not change any file.",
        "method" => d.name.to_s, "answers" => { "line" => line } }
    end
  end

  def review_apply(dir, tasks)
    tasks.each do |t|
      path = File.join(dir, t["file"])
      src = File.binread(path)
      raise "not #{t['from']} at #{t['file']}:#{t['offset']}" unless src.byteslice(t["offset"], t["from"].bytesize) == t["from"]

      File.binwrite(path, src.byteslice(0, t["offset"]) + t["to"] + src.byteslice(t["offset"] + t["from"].bytesize..))
    end
    system("git", "-C", dir, "commit", "-qa", "--amend", "--no-edit", exception: true)
  end

  def review_restore(dir, tasks)
    tasks.each do |t|
      path = File.join(dir, t["file"])
      src = File.binread(path)
      raise "not #{t['to']} at #{t['file']}:#{t['offset']}" unless src.byteslice(t["offset"], t["to"].bytesize) == t["to"]

      File.binwrite(path, src.byteslice(0, t["offset"]) + t["from"] + src.byteslice(t["offset"] + t["to"].bytesize..))
    end
    system("git", "-C", dir, "commit", "-qa", "--amend", "--no-edit", exception: true)
  end
end
