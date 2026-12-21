# frozen_string_literal: true

require "prism"
require_relative "../../core/lib/rax/terminal"

module Rax
  # The map of the project's Ruby code a session starts with (docs/design/ruby-behind.md 6): each file's classes,
  # modules, constants and method signatures, from Prism, with their line ranges. The agent then knows where a thing
  # is without reading whole files to find it, and can read only the lines it needs. Parsed, never evaluated.
  module Map
    CAP_BYTES = 32_000 # about 8,000 tokens
    MAX_FILES = 400
    MAX_FILE_BYTES = 512 * 1024
    SKIP = %r{\A(\.git|vendor|node_modules|tmp|log|\.rax|\.bundle|coverage)/}
    TEST = %r{\A(test|spec)/|_test\.rb\z|_spec\.rb\z}
    HEAD = "Map of this project's Ruby code (Prism; Lfirst-last are line ranges: read just those lines with " \
           "`sed -n 'first,lastp' FILE` or Read with offset and limit, instead of whole files):"

    module_function

    # The map as text, or "" when the project has no Ruby files.
    def text(project, cap: CAP_BYTES)
      files = Dir.glob("**/*.rb", base: project).reject { _1.match?(SKIP) }.sort.first(MAX_FILES)
      files = files.select { File.file?(File.join(project, _1)) && !File.symlink?(File.join(project, _1)) }
      return "" if files.empty?

      code, tests = files.partition { !_1.match?(TEST) }
      blocks = code.filter_map { block(project, _1) }
      test_line = tests.empty? ? nil : "tests: #{tests.map { "#{_1} (#{tests_in(project, _1)})" }.join(', ')}"
      fit(blocks, test_line, cap)
    end

    # [file line, [entry lines]] for one file.
    def block(project, path)
      full = File.join(project, path)
      return nil if File.size(full) > MAX_FILE_BYTES

      source = File.read(full)
      entries = []
      walk(Prism.parse(source).value, 0, entries)
      ["#{path} (#{source.count("\n")} lines)", entries]
    rescue SystemCallError, ArgumentError, EncodingError
      nil
    end

    def walk(node, depth, out)
      node.compact_child_nodes.each do |child|
        case child
        when Prism::ClassNode, Prism::ModuleNode
          kind = child.is_a?(Prism::ClassNode) ? "class" : "module"
          out << line(depth, child, "#{kind} #{child.constant_path.slice}#{superclass(child)}")
          walk(child, depth + 1, out)
        when Prism::DefNode
          out << line(depth, child, child.slice.lines.first.strip)
        when Prism::ConstantWriteNode
          out << line(depth, child, child.slice.lines.first.strip) if depth.positive?
        when Prism::CallNode
          if %i[attr_reader attr_writer attr_accessor include extend prepend].include?(child.name) && child.receiver.nil?
            out << line(depth, child, child.slice.lines.first.strip)
          else
            walk(child, depth, out)
          end
        else
          walk(child, depth, out) unless child.is_a?(Prism::BlockNode) && depth.zero?
        end
      end
    end

    def superclass(node) = node.is_a?(Prism::ClassNode) && node.superclass ? " < #{node.superclass.slice}" : ""

    def line(depth, node, text)
      loc = node.location
      range = loc.start_line == loc.end_line ? "L#{loc.start_line}" : "L#{loc.start_line}-#{loc.end_line}"
      "#{'  ' * (depth + 1)}#{range} #{Terminal.sanitize(text)[0, 110]}"
    end

    def tests_in(project, path)
      count = File.read(File.join(project, path)).scan(/^\s*def test_|^\s*(?:it|test)\s+["']/).size
      "#{count} tests"
    rescue SystemCallError, ArgumentError
      "?"
    end

    # Whole while it fits; then files with their classes and modules only; then file names only.
    def fit(blocks, test_line, cap)
      [->(e) { e }, ->(e) { e.grep(/\A\s+L[\d-]+ (class|module) /) }, ->(_) { [] }].each do |keep|
        text = [HEAD, *blocks.flat_map { |file, entries| [file, *keep.(entries)] }, test_line].compact.join("\n")
        return text if text.bytesize <= cap
      end
      [HEAD, *blocks.map(&:first)].join("\n").byteslice(0, cap).scrub("")
    end
  end
end
