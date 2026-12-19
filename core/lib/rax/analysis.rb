# frozen_string_literal: true

require "prism"
require "error_highlight"

module Rax
  # What the host learns from a turn's source with Prism (design 3.3, 7.5, 8.4): the syntax check, the caret
  # line of an error, and the definition statements restore runs again. The source is the code the host
  # journaled; the guest only names a node id and a line, which are looked up here as data.
  module Analysis
    # Top-level calls that define code (design 8.4), with or without a receiver.
    DEFINING_CALLS = %i[
      require require_relative load include extend prepend using private public protected module_function
      private_constant public_constant private_class_method public_class_method attr attr_reader attr_writer
      attr_accessor define_method alias_method remove_method undef_method
    ].freeze

    DEFINING_NODES = [
      Prism::DefNode, Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode, Prism::AliasMethodNode,
      Prism::UndefNode, Prism::ConstantWriteNode, Prism::ConstantOrWriteNode, Prism::ConstantAndWriteNode,
      Prism::ConstantOperatorWriteNode, Prism::ConstantPathWriteNode, Prism::ConstantPathOrWriteNode,
      Prism::ConstantPathAndWriteNode, Prism::ConstantPathOperatorWriteNode,
    ].freeze

    Statement = Data.define(:line, :last_line, :from, :to, :code)

    # The session's locals are the eval's outer scope, so the host parses as the guest compiles.
    def self.parse(code, locals)
      Prism.parse(code, scopes: [locals.map(&:to_sym)], line: 1)
    end

    # nil when the code parses, otherwise Prism's diagnostics with their lines and carets.
    def self.syntax_error(code, locals, file)
      result = parse(code, locals)
      return nil if result.errors.empty?

      lines = code.lines
      result.errors.first(5).map do |err|
        loc = err.location
        src = lines[loc.start_line - 1].to_s.chomp
        width = loc.start_line == loc.end_line ? [loc.end_column - loc.start_column, 1].max : 1
        "#{file}:#{loc.start_line}: #{err.message}\n    #{src}\n    #{' ' * loc.start_column}#{'^' * width}"
      end.join("\n")
    end

    # The source line and caret of the node the guest named, or nil when it cannot be found.
    def self.caret(code, locals, node_id, error_class)
      return nil unless node_id.is_a?(Integer)

      result = parse(code, locals)
      node = result.value.breadth_first_search { _1.node_id == node_id }
      return nil unless node

      point = error_class.to_s.end_with?("NameError", "NoMethodError") ? :name : nil
      spot = point ? ErrorHighlight.spot(node, point_type: point) : ErrorHighlight.spot(node)
      return nil unless spot && spot[:first_lineno] == spot[:last_lineno]

      src = spot[:snippet].to_s.chomp
      width = [spot[:last_column] - spot[:first_column], 1].max
      "    #{src}\n    #{' ' * spot[:first_column]}#{'^' * width}"
    rescue StandardError
      nil
    end

    # The top-level statements that define code (design 8.4). defined_lines are the lines of this turn where
    # the guest reported a definition; error_line, when the turn raised, is the line it raised at in this
    # turn: statements after it never ran.
    def self.definitions(code, locals, defined_lines: [], error_line: nil)
      result = parse(code, locals)
      return [] unless result.errors.empty?

      result.value.statements.body.filter_map do |node|
        loc = node.location
        next if error_line && loc.start_line > error_line
        next unless defining?(node) || defined_lines.any? { (loc.start_line..loc.end_line).cover?(_1) }

        Statement.new(line: loc.start_line, last_line: loc.end_line, from: loc.start_offset, to: loc.end_offset,
                      code: node.slice)
      end
    end

    def self.defining?(node)
      return true if DEFINING_NODES.any? { node.is_a?(_1) }
      return DEFINING_CALLS.include?(node.name) if node.is_a?(Prism::CallNode)
      return node.lefts.any? { constant_target?(_1) } || constant_target?(node.rest) if node.is_a?(Prism::MultiWriteNode)

      false
    end

    def self.constant_target?(node)
      node.is_a?(Prism::ConstantTargetNode) || node.is_a?(Prism::ConstantPathTargetNode)
    end
  end
end
