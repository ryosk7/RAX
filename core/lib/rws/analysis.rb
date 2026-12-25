# frozen_string_literal: true

require "error_highlight"

# Ruby::Prism loads here, before the host has other threads or a box. Its parser is set up once per process: the
# autoload does that where every box shares it, while `require "ruby/prism"` leaves every other box without it.
Ruby::Prism.parse("")

module RWS
  # What the host learns from a turn's source with Prism: the syntax check and the caret line
  # of an error. The source is the code the host
  # journaled; the guest only names a node id and a line, which are looked up here as data.
  module Analysis
    # The session's locals are the eval's outer scope, so the host parses as the guest compiles.
    def self.parse(code, locals)
      Ruby::Prism.parse(code, scopes: [locals.map(&:to_sym)], line: 1)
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

    # Which of the session's names a turn's code uses: every one it names, those it reads before it sets them, and
    # whether it may reach any of them without naming it.
    Names = Data.define(:used, :read, :all)
    REACHING_CALLS = { any: %i[binding eval instance_eval class_eval module_eval instance_exec local_variables local_variable_get
                               local_variable_set instance_variable_get instance_variable_set instance_variables],
                       by_name: %i[send __send__ public_send method public_method] }.freeze

    def self.names(code, locals)
      used = {}
      read = {}
      set = {}
      all = false
      note = lambda do |name, writes|
        used[name] = true
        writes ? set[name] = true : (read[name] = true unless set[name])
      end
      # In the order Ruby runs them: what is assigned comes before the assignment. blocks: how many blocks enclose the
      # node; nil in a def, class or module, where the session's locals are out of reach.
      visit = lambda do |node, blocks|
        case node
        when Ruby::Prism::DefNode, Ruby::Prism::ClassNode, Ruby::Prism::ModuleNode, Ruby::Prism::SingletonClassNode
          # A receiver, a superclass and the object of `class <<` are still the session's.
          inside = [node.body, (node.parameters if node.is_a?(Ruby::Prism::DefNode))].compact
          return node.compact_child_nodes.each { |child| visit.(child, inside.any? { _1.equal?(child) } ? nil : blocks) }
        when Ruby::Prism::BlockNode, Ruby::Prism::LambdaNode
          return node.compact_child_nodes.each { visit.(_1, blocks && (blocks + 1)) }
        when Ruby::Prism::MultiWriteNode
          visit.(node.value, blocks)
          return [*node.lefts, node.rest, *node.rights].compact.each { visit.(_1, blocks) }
        when Ruby::Prism::CallNode
          first = node.arguments&.arguments&.first
          called = REACHING_CALLS[:by_name].include?(node.name) ? (first.unescaped.to_sym if first.is_a?(Ruby::Prism::SymbolNode)) : node.name
          all ||= called.nil? || REACHING_CALLS[:any].include?(called) || (called == :load && node.receiver.nil?)
        when Ruby::Prism::ConstantReadNode then all ||= %i[TOPLEVEL_BINDING ObjectSpace].include?(node.name)
        end
        node.compact_child_nodes.each { visit.(_1, blocks) }
        kind = node.class.name[/::((?:LocalVariable|InstanceVariable|GlobalVariable|Constant)(?:Read|Write|Target|\w+Write)Node)\z/, 1] or return
        return if kind.start_with?("LocalVariable") && node.depth != blocks

        note.(node.name.to_s, kind.match?(/Variable(?:Write|Target)|Constant(?:Write|Target)/))
      end
      visit.(parse(code, locals).value, 0)
      Names.new(used: used.keys, read: read.keys, all: all)
    end
  end
end
