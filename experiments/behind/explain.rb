# A one-call answer to "where do I look?" after a failing test run (docs/design/ruby-behind.md 11), and its free
# check. Explain.text(output, project) takes minitest's output and gives, from Prism: each failing test's method
# (up to MAX_TESTS), and the whole methods of the project's own code (not test/) that the failure's backtrace and
# assertion lines name, each with line numbers. The check runs it on the failing `make verify` of each fast task and
# records whether the mutated line is in what it shows, and how many bytes it shows.
#   BEHIND_FAST=1 ruby experiments/behind/explain.rb
require "prism"
require "json"

module Explain
  MAX_TESTS = 2
  MAX_METHODS = 6
  MAX_LINES = 60
  FAILURE = /^\s*\d+\) (?:Failure|Error):\n(\S+)#(test_\S+?)(?: \[([^\]]+?):(\d+)\])?:\n((?:.+\n){0,30})/

  module_function

  def text(output, project)
    parts = []
    seen = {}
    output.scan(FAILURE).first(MAX_TESTS).each do |klass, name, file, line, body|
      test_file = file || body[%r{(test/\S+_test\.rb):\d+}, 1]
      if test_file && (d = def_named(project, test_file, name))
        parts << show(project, test_file, d, "#{klass}##{name}") unless seen[[test_file, d.location.start_line]]
        seen[[test_file, d.location.start_line]] = true
      end
      frames = body.scan(%r{((?:core/lib|lib|app)/\S+?\.rb):(\d+)}).uniq
      frames += called_in_test(project, test_file, name) if test_file
      frames += saying(project, body)
      frames.each do |f, l|
        d = def_at(project, f, l.to_i) or next
        key = [f, d.location.start_line]
        next if seen[key] || parts.size > MAX_METHODS

        seen[key] = true
        parts << show(project, f, d, nil, l.to_i)
      end
    end
    parts.join("\n")
  end

  CODE = %w[core/lib lib app].freeze
  STOP = %w[new call each map assert assert_equal assert_raises refute assert_includes assert_match raise puts p].freeze

  def code_files(project) = CODE.flat_map { Dir.glob("#{_1}/**/*.rb", base: project) }

  # The project's methods that the failing test calls by name, as [file, line] of their definitions.
  def called_in_test(project, file, name)
    d = def_named(project, file, name) or return []
    names = []
    queue = [d]
    until queue.empty?
      n = queue.shift
      names << n.name.to_s if n.is_a?(Prism::CallNode)
      queue.concat(n.compact_child_nodes)
    end
    names = (names.uniq - STOP).reject { _1.start_with?("assert", "refute") }
    code_files(project).flat_map do |f|
      defs(project, f).select { names.include?(_1.name.to_s) }.map { [f, _1.location.start_line.to_s] }
    end.first(4)
  end

  # The project's methods whose string literals share a run of 12 characters or more with the failure's message.
  def saying(project, body)
    message = body.lines.reject { _1.match?(%r{\A\s*(test|core|lib)/\S+:\d+}) }.join
    code_files(project).flat_map do |f|
      strings = []
      queue = [Prism.parse_file(File.join(project, f)).value]
      until queue.empty?
        n = queue.shift
        strings << n if n.is_a?(Prism::StringNode) && n.unescaped.size >= 12
        queue.concat(n.compact_child_nodes)
      end
      strings.select { |n| t = n.unescaped; (0..t.size - 12).any? { message.include?(t[_1, 12]) } }
             .map { [f, n_line(_1)] }
    end.uniq.first(3)
  end

  def n_line(node) = node.location.start_line.to_s

  def defs(project, file)
    path = File.join(project, file)
    return [] unless File.file?(path)

    list = []
    queue = [Prism.parse_file(path).value]
    until queue.empty?
      n = queue.shift
      list << n if n.is_a?(Prism::DefNode)
      queue.concat(n.compact_child_nodes)
    end
    list
  end

  def def_named(project, file, name) = defs(project, file).find { _1.name.to_s == name }

  def def_at(project, file, line)
    defs(project, file).select { _1.location.start_line <= line && line <= _1.location.end_line }
                       .min_by { _1.location.end_line - _1.location.start_line }
  end

  def show(project, file, d, label = nil, mark = nil)
    lines = File.readlines(File.join(project, file))
    from = d.location.start_line
    to = [d.location.end_line, from + MAX_LINES - 1].min
    body = (from..to).map { |n| "#{n == mark ? '>' : ' '}#{n}: #{lines[n - 1]}" }.join
    "#{file}:#{from}-#{d.location.end_line}#{label ? " (#{label})" : ''}\n#{body}"
  end
end

if $PROGRAM_NAME == __FILE__
  require_relative "run"
  require "open3"
  rows = Behind.mutations.map do |m|
    root = Dir.mktmpdir("rax-explain-")
    dir = Behind.project(root, m)
    out, = Open3.capture2e("make", "verify", "RUBY=#{Behind::STOCK_RUBY}", chdir: dir)
    text = Explain.text(out, dir)
    shown = text.scan(/^(\S+\.rb):(\d+)-(\d+)/).map { [_1, _2.to_i.._3.to_i] }
    hit = shown.any? { |f, r| f == m["file"] && r.cover?(m["line"]) }
    FileUtils.rm_rf(root)
    { id: m["id"], target: "#{m['file']}:#{m['line']}", shown: hit, methods: shown.size, bytes: text.bytesize }
  end
  rows.each { puts JSON.generate(_1) }
  puts "mutated line shown: #{rows.count { _1[:shown] }}/#{rows.size}; bytes median #{rows.map { _1[:bytes] }.sort[rows.size / 2]}"
end
