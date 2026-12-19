# frozen_string_literal: true

require "json"
require "fileutils"

module C9
  S9_IDS = %w[t01-count-open-tickets t02-sum-sales t04-filter-sort-engineers t05-student-averages
              t06-rename-drafts t08-regional-summary t10-category-totals].freeze
  ANSWER_NOTE = "\n\nWork in the current directory. Your final reply is your answer."

  # The fixture of the repository tasks: the .rb files of the pinned Ruby's standard library, under lib/.
  def self.stdlib_dir
    File.join(RbConfig::CONFIG.fetch("rubylibdir"))
  end

  def self.fixture_files
    @fixture_files ||= Dir.glob("**/*.rb", base: stdlib_dir).sort.to_h do |rel|
      ["lib/#{rel}", File.binread(File.join(stdlib_dir, rel)).force_encoding("UTF-8")]
    end
  end

  # Oracles computed from the fixture itself, so they hold for exactly the files the run sees.
  def self.repo_tasks
    files = fixture_files
    frozen = files.count { |_, t| t.include?("# frozen_string_literal: true") }
    defs = files.map { |p, t| [p, t.each_line.count { _1.match?(/\A\s*def /) }] }.sort_by { |p, n| [-n, p] }.first(3)
    net = files.select { |p, _| p.start_with?("lib/net/") }.sum { |_, t| t.each_line.count { !_1.strip.empty? } }
    todo = files.flat_map do |p, t|
      t.each_line.with_index(1).filter_map { |l, i| "#{p}:#{i}" if l.match?(/#.*\b(?:TODO|FIXME)\b/) }
    end.sort
    [
      { "id" => "r1-frozen-literal",
        "prompt" => "How many .rb files under lib/ (recursively) contain the exact text \"# frozen_string_literal: true\" " \
                    "anywhere in the file? Answer with just the number.",
        "files" => files, "checks" => [{ "answer_contains" => [frozen.to_s] }, { "files_unchanged" => [] }] },
      { "id" => "r2-most-methods",
        "prompt" => "Count, for every .rb file under lib/ (recursively), the lines that match the regular expression " \
                    "/\\A\\s*def / (optional leading whitespace, then \"def \"). Which three files have the most such " \
                    "lines? Answer with their paths relative to the current directory, most first, one per line.",
        "files" => files, "checks" => [{ "answer_contains" => defs.map(&:first) }] },
      { "id" => "r3-net-lines",
        "prompt" => "How many non-empty lines (lines with at least one non-whitespace character) are there in total " \
                    "in the .rb files under lib/net/ (recursively)? Answer with just the number.",
        "files" => files, "checks" => [{ "answer_contains" => [net.to_s] }] },
      { "id" => "r4-todo-list",
        "prompt" => "Find every line in the .rb files under lib/ (recursively) that has a comment containing the word " \
                    "TODO or FIXME (a \"#\" followed later on the same line by TODO or FIXME as a whole word). Write " \
                    "todo.txt with one line per match in the form <path>:<line number>, where path is relative to the " \
                    "current directory (it starts with lib/), sorted as plain strings. Answer with the number of matches.",
        "files" => files, "checks" => [{ "file_equals" => { "path" => "todo.txt", "text" => todo.join("\n") } },
                                       { "answer_contains" => [todo.size.to_s] }] },
    ]
  end

  def self.tasks
    s9 = JSON.parse(File.read(File.join(__dir__, "../s9/tasks.json"))).fetch("tasks").select { S9_IDS.include?(_1["id"]) }
    (s9 + repo_tasks).map { _1.merge("prompt" => _1["prompt"] + ANSWER_NOTE) }
  end
end
