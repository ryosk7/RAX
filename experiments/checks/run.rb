# frozen_string_literal: true

# Do the checks of .rws (D-0034) find problems before a person or a model does? Three parts, no model, no network:
#
#   1  real drift: the docs as they were before b2b4558, on the code after it; which of the corrected hunks do the
#      checks report (key.rb holds every hunk and its kind)
#   2  made drift: one change at a time to a copy of HEAD, of the kinds the checks are for; which do they report, and
#      what else do they report
#   3  every commit: the checks that read docs (paths, sections, citations) on each commit's tree; what they report
#
# Run from the repository root with the box Ruby (it has Ruby::Prism): ruby experiments/checks/run.rb [1] [2] [3]
# Writes experiments/checks/results/part{1,2,3}.json and prints a summary. The checks are those of .rws at HEAD.
require "json"
require "fileutils"
require "open3"
require "tmpdir"
require "stringio"
require_relative "key"

ROOT = File.expand_path("../..", __dir__)
# The first run wrote results/; a later run, RUN=run2, writes results/run2 and adds the kinds of the checks added since.
OUT = File.join(__dir__, "results", ENV.fetch("RUN", ""))
%w[decisions design evidence history].each { load File.join(ROOT, ".rws", "#{_1}.rb") }

def git(*args) = Open3.capture2("git", "-C", ROOT, *args).first

def extract(rev, dir)
  FileUtils.rm_rf(dir)
  FileUtils.mkdir_p(dir)
  system("git -C #{ROOT} archive #{rev} | tar -x -C #{dir}", exception: true)
end

def capture
  out = StringIO.new
  old = $stdout
  $stdout = out
  yield
  out.string.lines.drop(1).map(&:chomp) # the first line is the summary
ensure
  $stdout = old
end

def reports(dir, which = %i[design evidence history])
  which.flat_map do |w|
    capture { { design: Design, evidence: Evidence, history: History }.fetch(w).check(dir) }.map { "#{w}: #{_1}" }
  end
end

def part1(tmp)
  dir = File.join(tmp, "p1")
  extract(Key::AFTER, dir)
  files = git("diff", "--name-only", Key::BEFORE, Key::AFTER).lines.map(&:strip)
                                                             .select { _1.end_with?(".md") || _1 == "Makefile" || _1.include?("guest/driver.rb") }
  files.each { File.write(File.join(dir, _1), git("show", "#{Key::BEFORE}:#{_1}")) }
  hunks = []
  file = nil
  git("diff", "-U0", Key::BEFORE, Key::AFTER, "--", *files).each_line do |l|
    file = l[6..].strip if l.start_with?("+++ ")
    next unless (m = l.match(/\A@@ -(\d+)(?:,(\d+))? /))

    start = m[1].to_i
    len = (m[2] || "1").to_i
    hunks << { n: hunks.size + 1, file:, from: start, to: start + [len, 1].max - 1 }
  end
  raise "the key has #{Key::KINDS.size} hunks, the diff #{hunks.size}" unless hunks.size == Key::KINDS.size

  found = reports(dir)
  located = found.map { |r| [r, r[%r{ ([\w./-]+):(\d+) }, 1], r[%r{ [\w./-]+:(\d+) }, 1]&.to_i] }
  hunks.each do |h|
    h[:kind], h[:what] = Key::KINDS.fetch(h[:n])
    h[:reported] = located.select { |_, f, n| f == h[:file] && n && n.between?(h[:from], h[:to]) }.map(&:first)
  end
  outside = located.reject { |_, f, n| hunks.any? { |h| f == h[:file] && n && n.between?(h[:from], h[:to]) } }.map(&:first)
  { hunks:, outside:, all: found }
end

# One change to a copy of HEAD: the file, how its text changes (nil deletes it), the check, and what a report says.
Mutation = Struct.new(:kind, :what, :file, :change, :check, :expect)

def mutations(dir)
  list = []
  read = ->(rel) { File.read(File.join(dir, rel)) }
  docs = Design::CURRENT_DOCS.select { File.file?(File.join(dir, _1)) }
  doc_text = docs.map { read.(_1) }.join("\n")

  # A file a current doc names is moved away. The targets are every tracked file whose path a doc contains as text.
  git("ls-files").lines.map(&:strip).reject { docs.include?(_1) }.select { doc_text.include?(_1) }.each do |f|
    list << Mutation.new(:path, "#{f} moved away", f, nil, :design, "names #{f}")
  end

  # A frame field is renamed in the code, on a line that holds a frame's "t".
  %w[core/guest/driver.rb core/lib/rws/session.rb core/lib/rws/doctor.rb].each do |f|
    read.(f).lines.each_with_index do |line, i|
      next unless line.include?('"t" =>')

      line.scan(/"(\w+)" =>/).flatten.uniq.reject { _1 == "t" }.each do |key|
        change = ->(text) { l = text.lines; l[i] = l[i].sub(%("#{key}" =>), %("#{key}_x" =>)); l.join }
        list << Mutation.new(:frame, "#{f}:#{i + 1} #{key} renamed", f, change, :design, "field #{key}_x is not in the facts")
      end
    end
  end

  # A journal record's field is renamed, on a line that writes a record.
  %w[core/lib/rws/session.rb core/lib/rws/journal.rb].each do |f|
    read.(f).lines.each_with_index do |line, i|
      next unless line.match?(/(?:journal|append_durable)\(\s*:\w+/)

      line.scan(/[(,]\s*(\w+): /).flatten.uniq.each do |key|
        change = ->(text) { l = text.lines; l[i] = l[i].sub(/([(,]\s*)#{key}: /, "\\1#{key}_x: "); l.join }
        list << Mutation.new(:record, "#{f}:#{i + 1} #{key} renamed", f, change, :design, "field #{key}_x is not in the facts")
      end
    end
  end

  # A command is taken out, or one is added; a layer 3 command is renamed.
  cli = "core/lib/rws/cli.rb"
  Design::COMMANDS.select { _1.layer == 2 }.each do |c|
    change = ->(text) { text.sub(/(COMMANDS = %w\[[^\]]*?)\b#{c.name} /, '\1') }
    list << Mutation.new(:command, "#{c.name} taken out of COMMANDS", cli, change, :design, "#{c.name}: no such command")
  end
  list << Mutation.new(:command, "a command added", cli, ->(t) { t.sub("COMMANDS = %w[", "COMMANDS = %w[extra ") },
                       :design, "extra: a command in the code")
  %w[setup hook].each do |c|
    f = "agents/lib/rws/agent/commands.rb"
    list << Mutation.new(:command, "#{c} renamed", f, ->(t) { t.sub("add_command(\"#{c}\"", "add_command(\"#{c}2\"") },
                         :design, "#{c}2: a command in the code")
  end

  # An environment variable is renamed everywhere in the code, or a new one is read.
  code = Design::Check.files(dir)
  Design::ENV_VARS.each do |e|
    users = code.select { read.(_1).include?(e.name) }
    list << Mutation.new(:env, "#{e.name} renamed", users, ->(t) { t.gsub(/\b#{e.name}\b/, "#{e.name}2") }, :design,
                         "#{e.name}: in the facts, not in the code")
  end
  list << Mutation.new(:env, "a variable added", cli, ->(t) { t + %(\n# ENV["RWS_ADDED"]\n) }, :design, "RWS_ADDED")

  # A design section the code cites is renumbered.
  doc = "docs/design/rws-design.md"
  code.flat_map { read.(_1).scan(/\bdesign (\d+(?:\.\d+)*)/).flatten }.uniq.each do |s|
    change = ->(t) { t.sub(/^(#+) #{Regexp.escape(s)}\.? /, "\\1 #{s}9 ") }
    list << Mutation.new(:section, "section #{s} renumbered", doc, change, :design, "cites design #{s},")
  end

  # A number an Evidence run or a History attempt quotes changes in its source.
  (Evidence::RUNS.map { [_1.id, _1.file, _1.numbers, :evidence] } +
   History::ATTEMPTS.map { [_1.id, _1.source, _1.numbers, :history] }).each do |id, file, numbers, check|
    numbers.select { _1.match?(/\d/) }.each do |n|
      bumped = n.sub(/(\d)(?!.*\d)/) { ((Regexp.last_match(1).to_i + 1) % 10).to_s }
      list << Mutation.new(:number, "#{id}: #{n} becomes #{bumped}", file, ->(t) { t.gsub(n, bumped) }, check,
                           "#{id}: #{check == :evidence ? '' : '"'}#{n}")
    end
  end

  # A heading a History attempt rests on is renamed.
  History::ATTEMPTS.each do |a|
    change = ->(t) { t.sub(/^#{Regexp.escape(a.at)}/, "#{a.at} (renamed)") }
    list << Mutation.new(:heading, "#{a.id}: its heading renamed", a.source, change, :history, "#{a.id}: no heading")
  end

  # A current doc cites evidence that does not exist.
  docs.each do |d|
    list << Mutation.new(:citation, "#{d} cites E99", d, ->(t) { t + "\nA fact [measured: E99].\n" }, :evidence, "cites E99")
  end
  return list unless ENV["RUN"] # the kinds below are of the checks added after the first run

  # A current doc states an old Ruby or branch as current, or the Ruby moves on and the docs stay.
  docs.each do |d|
    list << Mutation.new(:state, "#{d} says Ruby 4.0.10", d, ->(t) { t + "\nrws runs CRuby 4.0.10.\n" }, :design,
                         "names Ruby 4.0.10 as current")
    list << Mutation.new(:state, "#{d} says rax-box", d, ->(t) { t + "\nThe box Ruby is built from `rax-box`.\n" },
                         :design, "names the branch rax-box as current")
  end
  list << Mutation.new(:state, ".ruby-version moves on", ".ruby-version", ->(t) { "4.2.0\n" }, :design,
                       "names Ruby 4.1.0 as current")
  # A doc's table lists a replaced decision, or a removed path as if it were there.
  list << Mutation.new(:decision, "D-0008 listed as binding", doc,
                       ->(t) { t.sub(/^(\| D-0011 \|)/, "| D-0008 | Ruby is pinned to 4.0.10 (security fixes). |\n\\1") },
                       :design, "lists D-0008 as binding")
  Design::REMOVED.each do |p|
    list << Mutation.new(:removed, "#{p} said to be there", docs.first, ->(t) { t + "\nSee `#{p}` for the details.\n" },
                         :design, "names #{p}, which was removed")
  end
  list
end

def part2(tmp)
  dir = File.join(tmp, "p2")
  extract("HEAD", dir)
  base = reports(dir)
  raise "HEAD is not clean: #{base.first(3)}" unless base.empty?

  mutations(dir).map do |m|
    files = Array(m.file)
    saved = files.to_h { [_1, File.read(File.join(dir, _1))] }
    files.each { |f| m.change ? File.write(File.join(dir, f), m.change.(saved[f])) : File.delete(File.join(dir, f)) }
    changed = files.any? { |f| !File.exist?(File.join(dir, f)) || File.read(File.join(dir, f)) != saved[f] }
    got = changed ? reports(dir, [m.check]) : []
    saved.each { |f, text| File.write(File.join(dir, f), text) }
    { kind: m.kind, what: m.what, applied: changed, reported: got, found: got.any? { _1.include?(m.expect) } }
  end
end

def part3(tmp)
  dir = File.join(tmp, "p3")
  git("rev-list", "--reverse", "HEAD").lines.map(&:strip).map do |rev|
    extract(rev, dir)
    design = File.join(dir, "docs/design/rws-design.md")
    old = File.join(dir, "docs/design/rax-design.md")
    FileUtils.cp(old, design) if !File.exist?(design) && File.exist?(old) # the design before the rename
    date = git("log", "-1", "--format=%ad", "--date=short", rev).strip
    got = Design::Check.paths(dir) + Design::Check.sections(dir) + Evidence.send(:cited_missing, dir)
    if ENV["RUN"]
      # The decisions as they stood that day: a decision made later does not yet replace anything.
      all = Decisions.instance_variable_get(:@all)
      Decisions.instance_variable_set(:@all, all.select { _1.date <= date })
      got += Design::Check.state(dir) + Design::Check.decisions(dir)
      Decisions.instance_variable_set(:@all, all)
    end
    { rev: rev[0, 7], date:, reported: got }
  end
end

parts = ARGV.empty? ? %w[1 2 3] : ARGV
FileUtils.mkdir_p(OUT)
Dir.mktmpdir("rws-checks", ENV["CHECKS_TMP"]) do |tmp|
  if parts.include?("1")
    r = part1(tmp)
    File.write(File.join(OUT, "part1.json"), JSON.pretty_generate(r))
    r[:hunks].group_by { _1[:kind] }.each do |kind, hs|
      puts "part 1, #{kind}: #{hs.count { !_1[:reported].empty? }} of #{hs.size} reported"
    end
    puts "part 1, reports outside every hunk: #{r[:outside].size}"
  end
  if parts.include?("2")
    r = part2(tmp)
    File.write(File.join(OUT, "part2.json"), JSON.pretty_generate(r))
    r.group_by { _1[:kind] }.each do |kind, ms|
      done = ms.select { _1[:applied] }
      puts "part 2, #{kind}: #{done.count { _1[:found] } } of #{done.size} found " \
           "(#{ms.size - done.size} not applied), #{done.sum { _1[:reported].size }} reports"
    end
  end
  if parts.include?("3")
    r = part3(tmp)
    File.write(File.join(OUT, "part3.json"), JSON.pretty_generate(r))
    puts "part 3: #{r.size} commits, #{r.count { _1[:reported].any? }} with reports, " \
         "#{r.flat_map { _1[:reported] }.map { _1.sub(/:\d+ /, ' ') }.uniq.size} distinct reports"
  end
end
