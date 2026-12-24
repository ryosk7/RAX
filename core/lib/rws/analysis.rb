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
  end
end
