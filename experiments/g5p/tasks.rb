# frozen_string_literal: true

# The G5' tasks (PROTOCOL.md): multi-step tasks that search, read, decide, edit and check, each over a project the
# task writes, with an oracle computed here from the same files. Every task is deterministic: the synthetic project
# comes from a fixed seed, the standard library from the pinned Ruby.

require "rbconfig"

module G5P
  SUFFIX = "\n\nWork in the current directory. Your final reply is your answer."

  def self.stdlib_files
    root = RbConfig::CONFIG.fetch("rubylibdir")
    Dir.glob("**/*.rb", base: root).sort.to_h { ["lib/#{_1}", File.binread(File.join(root, _1))] }
  end

  # A small application: 40 service files, call sites, a settings file with keys some code reads.
  def self.app_files
    rng = Random.new(5)
    files = {}
    keys = (1..30).map { "setting_#{_1}" }
    used = keys.each_with_index.reject { |_, i| (i % 4).zero? }.map(&:first)
    40.times do |i|
      calls = Array.new(rng.rand(1..4)) { "    fetch_user(id) if id.positive?" }
      lines = ["class Service#{i}", "  def run(id)", *calls, "    Settings.get(#{used[i % used.size].inspect})", "  end", "",
               "  def fetch_user_count = 0", "end", ""]
      lines.unshift("# frozen_string_literal: true", "") unless (i % 6).zero?
      files["app/services/service_#{i}.rb"] = lines.join("\n")
    end
    files["app/models/user.rb"] = "# frozen_string_literal: true\n\nmodule Users\n  def self.fetch_user(id) = id\nend\n"
    files["config/settings.yml"] = keys.map { "#{_1}: #{rng.rand(100)}" }.join("\n") + "\n"
    files
  end

  def self.tasks
    std = stdlib_files
    app = app_files
    [rename(app), frozen(app), settings(app), report(std), todos(std), review(std)]
  end

  # Rename a method and its calls, and nothing else (fetch_user_count stays).
  def self.rename(app)
    count = app.values.sum { _1.scan(/\bfetch_user\b/).size }
    { "id" => "m1", "files" => app,
      "prompt" => "Rename the method fetch_user to find_user: its definition and every call under app/. Do not change " \
                  "any other identifier (fetch_user_count stays). Reply with the number of occurrences you renamed." + SUFFIX,
      "check" => lambda do |files, answer|
        renamed = files.select { _1.start_with?("app/") }.values.sum { _1.scan(/\bfind_user\b/).size }
        [[files.values.none? { _1.match?(/\bfetch_user\b/) }, "fetch_user remains"],
         [renamed == count, "#{renamed} find_user, expected #{count}"],
         [files.values.sum { _1.scan("fetch_user_count").size } == app.values.sum { _1.scan("fetch_user_count").size },
          "fetch_user_count changed"],
         [answer.include?(count.to_s), "the reply does not say #{count}"]]
      end }
  end

  # Add the magic comment where it is missing, keeping everything else byte for byte.
  def self.frozen(app)
    missing = app.select { |p, t| p.end_with?(".rb") && !t.start_with?("# frozen_string_literal: true") }.keys.sort
    { "id" => "m2", "files" => app,
      "prompt" => "Every .rb file under app/ must start with the line `# frozen_string_literal: true` followed by an " \
                  "empty line. Add it to the files that lack it, change nothing else, and reply with the list of files " \
                  "you changed." + SUFFIX,
      "check" => lambda do |files, answer|
        fixed = missing.all? { files[_1] == "# frozen_string_literal: true\n\n#{app[_1]}" }
        untouched = (app.keys - missing).all? { files[_1] == app[_1] }
        [[fixed, "a file was not fixed exactly"], [untouched, "another file changed"],
         [missing.all? { answer.include?(File.basename(_1)) }, "the reply does not list every changed file"]]
      end }
  end

  # Cross-file: remove settings no code reads.
  def self.settings(app)
    keys = app["config/settings.yml"].lines.map { _1.split(":").first }
    read = app.values.join.scan(/Settings\.get\("([^"]+)"\)/).flatten.uniq
    unused = keys - read
    { "id" => "m3", "files" => app,
      "prompt" => "config/settings.yml has keys that no file under app/ reads with Settings.get. Remove those lines from " \
                  "the YAML, keep the other lines as they are and in order, and reply with the removed keys." + SUFFIX,
      "check" => lambda do |files, answer|
        expected = app["config/settings.yml"].lines.reject { unused.include?(_1.split(":").first) }.join
        [[files["config/settings.yml"] == expected, "settings.yml is not as expected"],
         [unused.all? { answer.match?(/\b#{_1}\b/) }, "the reply does not name every removed key"]]
      end }
  end

  # Aggregate the standard library and write a report.
  def self.report(std)
    counts = std.group_by { |p, _| p.split("/")[1].delete_suffix(".rb") }
                .transform_values { |fs| fs.sum { |_, t| t.each_line.count { _1.match?(/\A\s*def /) } } }
    top = counts.sort_by { |d, n| [-n, d] }.first(10)
    { "id" => "m4", "files" => std,
      "prompt" => "Under lib/, group the .rb files by their first path component below lib/ (a top-level file " \
                  "lib/x.rb is group x). Count the lines matching /\\A\\s*def / in each group. Write REPORT.md with " \
                  "one line per group for the ten largest, \"<group>: <count>\", largest first, ties by name." + SUFFIX,
      "check" => lambda do |files, _answer|
        lines = files["REPORT.md"].to_s.lines.map(&:strip).grep(/\A\S+: \d+\z/)
        [[lines == top.map { "#{_1}: #{_2}" }, "REPORT.md is not the expected ten lines"]]
      end }
  end

  # Extract, group and write.
  def self.todos(std)
    hits = std.flat_map { |p, t| t.each_line.with_index(1).select { |l, _| l.match?(/#.*\b(TODO|FIXME)\b/) }.map { [p, _2] } }
    by_dir = hits.group_by { File.dirname(_1[0]) }.transform_values(&:size)
    { "id" => "m5", "files" => std,
      "prompt" => "Find the comments under lib/ that contain TODO or FIXME as a word (a # comment, the word anywhere after " \
                  "it). Write TODO.md: for each directory that has any, a line \"<directory>: <count>\" (directory as " \
                  "in lib/net), sorted by directory. Reply with the total." + SUFFIX,
      "check" => lambda do |files, answer|
        lines = files["TODO.md"].to_s.lines.map(&:strip).grep(/\A\S+: \d+\z/)
        [[lines == by_dir.sort.map { "#{_1}: #{_2}" }, "TODO.md is not as expected"],
         [answer.include?(hits.size.to_s), "the reply does not say #{hits.size}"]]
      end }
  end

  # Several questions over the same data, asked in one task.
  def self.review(std)
    defs = std.to_h { |p, t| [p, t.each_line.count { _1.match?(/\A\s*def /) }] }
    biggest = defs.max_by { |p, n| [n, p] }.first
    no_defs = defs.count { |_, n| n.zero? }
    frozen = std.count { |_, t| t.lines.first(3).any? { _1.include?("frozen_string_literal: true") } }
    { "id" => "m6", "files" => std,
      "prompt" => "About the .rb files under lib/, answer three questions, one per line, as \"a: ...\", \"b: ...\", " \
                  "\"c: ...\": (a) the path of the file with the most lines matching /\\A\\s*def / (ties: the last " \
                  "path in sort order); (b) how many files have no such line; (c) how many files have " \
                  "\"frozen_string_literal: true\" in their first three lines." + SUFFIX,
      "check" => lambda do |_files, answer|
        [[answer.include?(biggest), "(a) not #{biggest}"], [answer.match?(/b:\D*#{no_defs}\b/), "(b) not #{no_defs}"],
         [answer.match?(/c:\D*#{frozen}\b/), "(c) not #{frozen}"]]
      end }
  end
end
