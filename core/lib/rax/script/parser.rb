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
        block_node block_parameters_node parameters_node required_parameter_node regular_expression_node
        def_node
      ].freeze

      # Allowed only where check marks them: multi_target_node inside block
      # parameters, block_argument_node with a Symbol (`map(&:upcase)`),
      # optional and keyword parameters of a def.
      CONTEXTUAL = %i[multi_target_node block_argument_node optional_parameter_node
                      required_keyword_parameter_node optional_keyword_parameter_node].freeze

      # What a def may be called: a plain method name.
      FUNCTION_NAME = /\A[a-z_][a-zA-Z0-9_]*[?!]?\z/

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
        x_string_node: "shell commands are not supported; use a capability",
        interpolated_x_string_node: "shell commands are not supported; use a capability",
        lambda_node: "lambdas are not supported",
        block_argument_node: "passing a block with & is supported only as &:method_name",
        multi_target_node: "nested assignment targets are supported only in block parameters",
        yield_node: "yield is not supported",
        self_node: "self is not available",
        interpolated_symbol_node: "dynamic symbols are not supported; use a String",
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

      # A parsed snippet: the tree and the Regexp compiled for each regular
      # expression literal (by node identity).
      Parsed = Data.define(:program, :regexps)

      # Returns the Parsed snippet. locals are the names already bound in the
      # session, so Prism reads them as variables.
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
        regexps = check(result.value, limits)
        Parsed.new(program: result.value, regexps: regexps)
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
        allowed_contextual = {}.compare_by_identity
        regexps = {}.compare_by_identity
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
          if CONTEXTUAL.include?(type)
            unsupported!(node) unless allowed_contextual.key?(node)
          else
            unsupported!(node) unless ALLOWED.include?(type)
          end
          check_node(node, allowed_constants, allowed_contextual, regexps, limits)
          node.compact_child_nodes.each { |child| stack << [child, depth + 1] }
        end
        regexps
      end

      def self.check_node(node, allowed_constants, allowed_contextual, regexps, limits)
        case node
        when Prism::RescueNode
          node.exceptions.each do |exception|
            unless CONSTANT_NODES.include?(exception.type)
              raise Unsupported.new("`rescue` takes error class names, such as `rescue KeyError, TypeError => e`",
                                    line: exception.location.start_line)
            end

            allowed_constants[exception] = true
          end
        when Prism::CallNode
          if node.receiver.nil? && node.name == :raise && node.arguments
            first = node.arguments.arguments.first
            allowed_constants[first] = true if first && CONSTANT_NODES.include?(first.type)
          end
          if node.block.is_a?(Prism::BlockArgumentNode)
            unless node.block.expression.is_a?(Prism::SymbolNode)
              raise Unsupported.new("passing a block with & is supported only as &:method_name",
                                    line: node.location.start_line)
            end

            allowed_contextual[node.block] = true
          end
        when Prism::BlockParametersNode
          unsupported_parameters!(node) unless node.locals.empty?
          mark_targets(node.parameters, allowed_contextual) if node.parameters
        when Prism::DefNode
          check_def(node, allowed_contextual)
        when Prism::ParametersNode
          return if allowed_contextual.key?(node)

          plain = node.optionals.empty? && node.rest.nil? && node.posts.empty? && node.keywords.empty? &&
                  node.keyword_rest.nil? && node.block.nil?
          unsupported_parameters!(node) unless plain
        when Prism::MultiTargetNode
          unsupported_parameters!(node) unless node.rest.nil? && node.rights.empty?
        when Prism::RegularExpressionNode
          regexps[node] = compile_regexp(node, limits)
        end
      end

      # def name(a, b = 1, c:, d: 2) without a receiver, rest, block
      # parameters or a def inside it (design 5.3).
      def self.check_def(node, allowed)
        line = node.location.start_line
        raise Unsupported.new("def with a receiver is not supported; define a plain function", line: line) if node.receiver
        unless FUNCTION_NAME.match?(node.name.name)
          raise Unsupported.new("`def #{node.name}` is not supported: a function name is a plain method name", line: line)
        end

        parameters = node.parameters
        if parameters
          plain = parameters.rest.nil? && parameters.posts.empty? && parameters.keyword_rest.nil? &&
                  parameters.block.nil? && parameters.requireds.all?(Prism::RequiredParameterNode)
          unless plain
            raise Unsupported.new("def parameters are supported only as names, `name = default`, `key:` and " \
                                  "`key: default`", line: line)
          end

          allowed[parameters] = true
          (parameters.optionals + parameters.keywords).each { |parameter| allowed[parameter] = true }
        end
        stack = node.body ? [node.body] : []
        until stack.empty?
          inner = stack.pop
          raise Unsupported.new("def inside def is not supported", line: inner.location.start_line) if inner.is_a?(Prism::DefNode)

          stack.concat(inner.compact_child_nodes)
        end
      end

      def self.mark_targets(parameters, allowed)
        stack = parameters.requireds.dup
        until stack.empty?
          target = stack.pop
          next unless target.is_a?(Prism::MultiTargetNode)

          allowed[target] = true
          stack.concat(target.lefts)
        end
      end

      def self.unsupported_parameters!(node)
        raise Unsupported.new("block parameters are supported only as plain names and (a, b) groups",
                              line: node.location.start_line)
      end

      def self.compile_regexp(node, limits)
        line = node.location.start_line
        if node.once? || node.ascii_8bit? || node.euc_jp? || node.windows_31j?
          raise Unsupported.new("regular expression flags other than i, m, x are not supported", line: line)
        end

        options = 0
        options |= Regexp::IGNORECASE if node.ignore_case?
        options |= Regexp::EXTENDED if node.extended?
        options |= Regexp::MULTILINE if node.multi_line?
        regexp = begin
          Regexp.new(node.content, options, timeout: limits.regexp_timeout)
        rescue RegexpError => e
          raise SyntaxError.new("invalid regular expression: #{Render.truncate(e.message)}", line: line)
        end
        unless Regexp.linear_time?(regexp)
          raise Unsupported.new("this regular expression could take more than linear time (back-references or " \
                                "similar); rewrite it without them", line: line)
        end

        regexp.freeze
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

      private_class_method :syntax_error!, :check, :check_node, :check_def, :mark_targets, :unsupported_parameters!, :compile_regexp,
                           :unsupported!
    end
  end
end
