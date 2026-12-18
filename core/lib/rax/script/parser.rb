# frozen_string_literal: true

# Prism is pinned to the default gem of the pinned Ruby (D-0008), so a
# snippet parses the same way in every run and in replay. With RubyGems
# loaded a newer installed prism gem would otherwise win.
gem "prism", Rax::Script::PRISM_VERSION if defined?(Gem) && !defined?(Prism)
require "prism"

module Rax
  module Script
    unless Prism::VERSION == PRISM_VERSION
      raise LoadError, "RAX Script needs Prism #{PRISM_VERSION}, got #{Prism::VERSION}"
    end

    # Parses a snippet and checks it against the node allowlist before
    # anything runs (design 5.1, 5.3, 5.6): a snippet outside the subset is
    # rejected whole, so it never performs part of its effects.
    module Parser
      # Node types of v1 (design 5.3). Everything else is Unsupported.
      ALLOWED = %i[
        program_node statements_node parentheses_node
        integer_node float_node string_node interpolated_string_node embedded_statements_node symbol_node
        array_node hash_node assoc_node keyword_hash_node implicit_node range_node nil_node true_node false_node
        local_variable_read_node local_variable_write_node local_variable_operator_write_node
        local_variable_or_write_node local_variable_and_write_node multi_write_node local_variable_target_node
        if_node unless_node else_node case_node when_node while_node until_node and_node or_node
        return_node next_node break_node begin_node rescue_node ensure_node rescue_modifier_node
        call_node arguments_node index_operator_write_node index_or_write_node index_and_write_node
      ].freeze

      # Constants appear only as error classes in rescue and raise.
      CONSTANT_NODES = %i[constant_read_node constant_path_node].freeze

      # What the LLM should use instead (design 5.5).
      HINTS = {
        constant_read_node: "constants are not available, except error classes in rescue and raise",
        constant_path_node: "constants are not available, except error classes in rescue and raise",
        instance_variable_read_node: "instance variables are not supported; use a local variable",
        instance_variable_write_node: "instance variables are not supported; use a local variable",
        global_variable_read_node: "global variables are not supported; use a local variable",
        global_variable_write_node: "global variables are not supported; use a local variable",
        class_variable_read_node: "class variables are not supported; use a local variable",
        class_node: "class definitions are not supported; use Hashes and Arrays",
        module_node: "module definitions are not supported; use Hashes and Arrays",
        singleton_class_node: "singleton classes are not supported",
        def_node: "def is not supported yet",
        x_string_node: "shell commands are not supported; use a capability",
        interpolated_x_string_node: "shell commands are not supported; use a capability",
        lambda_node: "lambdas are not supported",
        block_node: "blocks are not supported yet",
        block_argument_node: "passing a block with & is not supported",
        yield_node: "yield is not supported",
        self_node: "self is not available",
        interpolated_symbol_node: "dynamic symbols are not supported; use a String",
        regular_expression_node: "regular expressions are not supported yet",
        interpolated_regular_expression_node: "interpolated regular expressions are not supported",
        defined_node: "defined? is not supported",
        splat_node: "splat (*) is not supported; pass an Array",
        assoc_splat_node: "double splat (**) is not supported; pass a Hash",
        for_node: "for loops are not supported; use while",
        rational_node: "Rational literals are not supported",
        imaginary_node: "Complex literals are not supported",
        source_file_node: "__FILE__ is not available",
        source_line_node: "__LINE__ is not available",
        source_encoding_node: "__ENCODING__ is not available",
        pre_execution_node: "BEGIN blocks are not supported",
        post_execution_node: "END blocks are not supported",
        alias_method_node: "alias is not supported",
        undef_node: "undef is not supported",
        retry_node: "retry is not supported; use a while loop",
        redo_node: "redo is not supported",
        case_match_node: "pattern matching (case/in) is not supported; use case/when",
        match_predicate_node: "pattern matching is not supported",
        match_required_node: "pattern matching is not supported",
        call_operator_write_node: "attribute assignment is not supported",
        call_or_write_node: "attribute assignment is not supported",
        call_and_write_node: "attribute assignment is not supported",
        numbered_parameters_node: "numbered block parameters are not supported",
        it_local_variable_read_node: "`it` is not supported",
      }.freeze

      # Returns the ProgramNode of source. locals are the names already
      # bound in the session, so Prism reads them as variables.
      def self.parse(source, locals:, limits:)
        unless source.is_a?(String) && source.encoding == Encoding::UTF_8 && source.valid_encoding?
          raise SyntaxError.new("the snippet must be valid UTF-8", line: 1)
        end
        if source.bytesize > limits.max_source_bytes
          raise BudgetExceeded.new("the snippet is #{source.bytesize} bytes; the limit is #{limits.max_source_bytes}", line: 1)
        end

        result = begin
          Prism.parse(source, scopes: [locals.map(&:to_sym)])
        rescue SystemStackError
          raise BudgetExceeded.new("the snippet is nested too deeply to parse", line: 1)
        end
        syntax_error!(source, result.errors) unless result.errors.empty?
        check(result.value, limits)
        result.value
      end

      def self.syntax_error!(source, errors)
        first = errors.first
        line = first.location.start_line
        column = first.location.start_column
        content = source.lines[line - 1].to_s.chomp
        detail = +"  #{line} | #{Render.truncate(content)}\n  #{" " * line.to_s.length} | #{" " * column}^ #{first.message}"
        detail << "\n  (#{errors.length - 1} more syntax error(s) after this one)" if errors.length > 1
        raise SyntaxError.new("syntax error", line: line, detail: detail)
      end

      # Walks the tree without recursion: checks the depth cap and every
      # node against the allowlist.
      def self.check(program, limits)
        allowed_constants = {}.compare_by_identity
        stack = [[program, 1]]
        until stack.empty?
          node, depth = stack.pop
          if depth > limits.max_ast_depth
            raise BudgetExceeded.new("the snippet is nested deeper than #{limits.max_ast_depth}", line: node.location.start_line)
          end

          type = node.type
          if CONSTANT_NODES.include?(type)
            unsupported!(node) unless allowed_constants.key?(node)
            name = constant_name(node)
            unless ERROR_CLASSES.key?(name)
              raise Unsupported.new("`#{name}` is not an error class RAX Script knows " \
                                    "(known: #{ERROR_CLASSES.keys.join(", ")})", line: node.location.start_line)
            end
            next
          end
          unsupported!(node) unless ALLOWED.include?(type)
          mark_error_class_positions(node, allowed_constants)
          node.compact_child_nodes.each { |child| stack << [child, depth + 1] }
        end
      end

      def self.mark_error_class_positions(node, allowed)
        case node
        when Prism::RescueNode
          node.exceptions.each { |e| allowed[e] = true if CONSTANT_NODES.include?(e.type) }
        when Prism::CallNode
          if node.receiver.nil? && node.name == :raise && node.arguments
            first = node.arguments.arguments.first
            allowed[first] = true if first && CONSTANT_NODES.include?(first.type)
          end
        end
      end

      # The name of a constant node ("NameError", "Rax::Denied").
      def self.constant_name(node)
        case node
        when Prism::ConstantReadNode then node.name.to_s
        when Prism::ConstantPathNode
          parent = node.parent
          return "::#{node.name}" if parent.nil?
          return "?" unless CONSTANT_NODES.include?(parent.type)

          "#{constant_name(parent)}::#{node.name}"
        end
      end

      def self.unsupported!(node)
        type = node.type
        what = node.slice.lines.first.to_s.strip
        what = "#{what[0, 60]}..." if what.length > 60
        hint = HINTS.fetch(type) { "#{type.to_s.delete_suffix("_node").tr("_", " ")} is not supported" }
        raise Unsupported.new("`#{what}` is not supported in RAX Script: #{hint}", line: node.location.start_line)
      end

      private_class_method :syntax_error!, :check, :mark_error_class_positions, :unsupported!
    end
  end
end
