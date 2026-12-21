# Picks the debugging tasks of the ruby-behind test (docs/design/ruby-behind.md 4) before any run: one-token
# mutations of the code at commit a74e84e (its own tests pass there), found with Prism, shuffled with a fixed seed,
# and kept when `make verify` then fails in 1 to 4 tests. Free: it runs no model. Writes mutations.json.
# With BEHIND_FAST=1 (section 8): without test/core/recovery_test.rb (88 of the suite's ~100 seconds), another
# seed, none of mutations.json's, written to fast.json.
#   [BEHIND_FAST=1] ruby experiments/behind/mutate.rb
require "json"
require "prism"
require "tmpdir"
require "fileutils"
require "open3"

COMMIT = "a74e84e"
REPO = File.expand_path("../..", __dir__)
RUBY = File.expand_path(ENV.fetch("BEHIND_RUBY", "~/.local/share/rv/rubies/ruby-4.0.10/bin/ruby"))
FILES = %w[journal recovery vault audit session observation canonical_json blob_store effects loop session_keys]
          .map { "core/lib/rax/#{_1}.rb" }
SWAP = { "==" => "!=", "!=" => "==", "<" => "<=", "<=" => "<", ">" => ">=", ">=" => ">", "first" => "last",
         "last" => "first", "empty?" => "any?", "any?" => "empty?", "+" => "-", "-" => "+" }.freeze
WANT = 12
WORKERS = 4
FAST = ENV["BEHIND_FAST"] == "1"
DROP = "test/core/recovery_test.rb"

def candidates(base)
  FILES.flat_map do |file|
    source = File.read(File.join(base, file))
    list = []
    queue = [Prism.parse(source).value]
    until queue.empty?
      n = queue.shift
      queue.concat(n.compact_child_nodes)
      case n
      when Prism::CallNode
        to = SWAP[n.name.to_s]
        loc = n.message_loc
        list << [loc.start_offset, loc.length, loc.slice, to, loc.start_line] if to && loc && loc.slice == n.name.to_s
      when Prism::AndNode, Prism::OrNode
        op = n.operator_loc
        to = { "&&" => "||", "||" => "&&" }[op.slice]
        list << [op.start_offset, op.length, op.slice, to, op.start_line] if to
      when Prism::IntegerNode
        list << [n.location.start_offset, n.location.length, n.slice, (n.value + 1).to_s, n.location.start_line] if n.slice.match?(/\A\d+\z/) && n.value < 1000
      when Prism::TrueNode, Prism::FalseNode
        list << [n.location.start_offset, n.location.length, n.slice, n.slice == "true" ? "false" : "true", n.location.start_line]
      end
    end
    list.map { |off, len, from, to, line| { "file" => file, "line" => line, "offset" => off, "length" => len, "from" => from, "to" => to } }
  end
end

def apply(dir, m)
  path = File.join(dir, m["file"])
  bytes = File.binread(path)
  bytes[m["offset"], m["length"]] = m["to"].b
  File.binwrite(path, bytes)
end

def failing(dir)
  out, = Open3.capture2e("timeout", "300", "make", "verify", "RUBY=#{RUBY}", chdir: dir)
  return nil unless (summary = out.lines.grep(/^\d+ runs, /).last)

  out.scan(/^\s*\d+\) (?:Failure|Error):\n(\S+#test_\S+?)(?: \[|:)/).flatten.uniq.then { _1.empty? ? [] : _1 } if summary.match?(/[1-9]\d* (failures|errors)/)
end

root = Dir.mktmpdir("rax-mutate-")
base = File.join(root, "base")
FileUtils.mkdir_p(base)
system("sh", "-c", "git -C #{REPO.dump} archive #{COMMIT} | tar -x -C #{base.dump}", exception: true)
FileUtils.rm_f(File.join(base, DROP)) if FAST
used = JSON.parse(File.read(File.join(__dir__, "mutations.json"))).map { [_1["file"], _1["offset"]] }
pool = candidates(base).shuffle(random: Random.new(FAST ? 11 : 7))
pool.reject! { used.include?([_1["file"], _1["offset"]]) } if FAST
kept = []
lock = Mutex.new
(FAST ? 12 : WORKERS).times.map do |w|
  Thread.new do
    dir = File.join(root, "w#{w}")
    loop do
      m = lock.synchronize { kept.size < WANT ? pool.shift : nil } or break
      FileUtils.rm_rf(dir)
      FileUtils.cp_r(base, dir)
      apply(dir, m)
      tests = failing(dir)
      next unless tests && (1..4).cover?(tests.size)

      lock.synchronize do
        kept << m.merge("failing" => tests) if kept.size < WANT
        warn "#{kept.size}/#{WANT}: #{m['file']}:#{m['line']} #{m['from']} -> #{m['to']} (#{tests.size} failing)"
      end
    end
  end
end.each(&:join)
FileUtils.rm_rf(root)
kept.sort_by! { [_1["file"], _1["offset"]] }
kept.each_with_index { |m, i| m["id"] = format(FAST ? "f%02d" : "m%02d", i + 1) }
File.write(File.join(__dir__, FAST ? "fast.json" : "mutations.json"), JSON.pretty_generate(kept) + "\n")
puts "#{kept.size} mutations kept"
