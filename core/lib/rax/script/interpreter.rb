# frozen_string_literal: true

require "did_you_mean"

module Rax
  module Script
    # The tree-walking interpreter (design 5.1-5.6). It evaluates a checked
    # Prism tree over RAX values. Every node evaluation costs one step; the
    # step budget is deterministic. Core methods are reached only through
    # Methods::TABLES; nothing from the snippet reaches eval or reflective
    # dispatch.
    class Interpreter
      attr_reader :steps, :output, :output_truncated, :finished, :effects

      # Marks the child Fibers of concurrently (fiber-local, not inherited).
      CHILD_KEY = :__rax_script_child

      def initialize(source:, locals:, limits:, functions: {}, tools: [])
        @source = source
        @functions = functions
        @parsed_functions = {}
        @depth = 0
        @tools = tools.to_h { |tool| [tool.target.delete_prefix("tool:"), tool] }.freeze
        @output = +""
        @output_truncated = false
        @finished = false
        @effects = 0
        @locals = locals
        @limits = limits
        @steps = 0
        @alloc = 0
        # Wall time excludes the time spent in effects (and their approvals),
        # which has its own cap (design 10). The clock is read only when one of
        # these budgets is set.
        @timed = !limits.max_wall_ms.nil? || !limits.max_effect_ms.nil?
        @started = @timed ? now : 0.0
        @effect_seconds = 0.0
        @regexps = {}.compare_by_identity
      end

      # Evaluates the program and returns the value of its last statement
      # (or of a top-level return).
      def run(parsed)
        @regexps = parsed.regexps
        evaluate(parsed.program)
      rescue ReturnSignal => e
        e.value
      rescue FinishSignal => e
        @finished = true
        e.value
      rescue BreakSignal, NextSignal
        raise InternalError, "break or next escaped its loop"
      end

      private

      # Every nested evaluation counts against max_eval_depth, so how deep
      # a snippet may recurse (through nesting, blocks or functions) does not
      # depend on the Ruby stack it runs on (design 5.6).
      def evaluate(node)
        charge(1)
        @depth += 1
        raise BudgetExceeded, "evaluation nested deeper than #{@limits.max_eval_depth}" if @depth > @limits.max_eval_depth

        dispatch(node)
      rescue RaxError, Fatal => e
        raise e.with_line(node.location.start_line)
      ensure
        @depth -= 1
      end

      def evaluate_opt(node)
        node ? evaluate(node) : nil
      end

      def dispatch(node)
        case node
        when Prism::ProgramNode then evaluate(node.statements)
        when Prism::StatementsNode then statements(node)
        when Prism::ParenthesesNode then evaluate_opt(node.body)
        when Prism::IntegerNode then admit(node.value)
        when Prism::FloatNode then node.value
        when Prism::StringNode then string_literal(node)
        when Prism::InterpolatedStringNode then interpolated(node)
        when Prism::SymbolNode then symbol_literal(node)
        when Prism::ArrayNode then array_literal(node)
        when Prism::HashNode, Prism::KeywordHashNode then hash_literal(node)
        when Prism::ImplicitNode then evaluate(node.value)
        when Prism::RangeNode then range_literal(node)
        when Prism::RegularExpressionNode then @regexps.fetch(node)
        when Prism::NilNode then nil
        when Prism::TrueNode then true
        when Prism::FalseNode then false
        when Prism::LocalVariableReadNode then @locals[node.name.name]
        when Prism::LocalVariableWriteNode then @locals[node.name.name] = evaluate(node.value)
        when Prism::LocalVariableOperatorWriteNode then operator_write(node)
        when Prism::LocalVariableOrWriteNode then or_write(node)
        when Prism::LocalVariableAndWriteNode then and_write(node)
        when Prism::MultiWriteNode then multi_write(node)
        when Prism::IfNode then conditional(node.predicate, node.statements, node.subsequent, true)
        when Prism::UnlessNode then conditional(node.predicate, node.statements, node.else_clause, false)
        when Prism::ElseNode then evaluate_opt(node.statements)
        when Prism::CaseNode then case_when(node)
        when Prism::WhileNode then loop_while(node, true)
        when Prism::UntilNode then loop_while(node, false)
        when Prism::AndNode then (left = evaluate(node.left)) ? evaluate(node.right) : left
        when Prism::OrNode then (left = evaluate(node.left)) ? left : evaluate(node.right)
        when Prism::ReturnNode then raise ReturnSignal, jump_value(node.arguments)
        when Prism::BreakNode then raise BreakSignal, jump_value(node.arguments)
        when Prism::NextNode then raise NextSignal, jump_value(node.arguments)
        when Prism::BeginNode then begin_block(node)
        when Prism::RescueModifierNode then rescue_modifier(node)
        when Prism::CallNode then call(node)
        when Prism::DefNode then define_function(node)
        when Prism::IndexOperatorWriteNode then index_operator_write(node)
        when Prism::IndexOrWriteNode then index_logical_write(node, :or)
        when Prism::IndexAndWriteNode then index_logical_write(node, :and)
        else raise InternalError, "no evaluation for #{node.type}"
        end
      end

      def statements(node)
        value = nil
        node.body.each { |statement| value = evaluate(statement) }
        value
      end

      # -- literals ---------------------------------------------------------

      def string_literal(node)
        text = node.unescaped.dup.force_encoding(Encoding::UTF_8)
        raise RaxError.new("EncodingError", "invalid byte sequence in UTF-8 in a String literal") unless text.valid_encoding?

        admit(text)
      end

      def interpolated(node)
        out = +""
        node.parts.each do |part|
          piece =
            case part
            when Prism::StringNode then string_literal(part)
            when Prism::EmbeddedStatementsNode
              Display.to_s(evaluate_opt(part.statements), max_bytes: @limits.max_string_bytes, max_depth: @limits.max_value_depth)
            else raise InternalError, "interpolation part #{part.type}"
            end
          Methods.over!("a String of bytes", out.bytesize + piece.bytesize, @limits.max_string_bytes)
          out << piece
        end
        admit(out)
      end

      def symbol_literal(node)
        text = node.unescaped.dup.force_encoding(Encoding::UTF_8)
        raise RaxError.new("EncodingError", "invalid byte sequence in UTF-8 in a Symbol literal") unless text.valid_encoding?

        text.to_sym
      end

      def array_literal(node)
        array = node.elements.map { |element| evaluate(element) }
        admit(array)
      end

      def hash_literal(node)
        hash = {}
        node.elements.each do |assoc|
          key = evaluate(assoc.key)
          value = evaluate(assoc.value)
          check_hash_key!(key)
          hash[key] = value
        end
        admit(hash)
      end

      def range_literal(node)
        first = evaluate_opt(node.left)
        last = evaluate_opt(node.right)
        unless [first, last].all? { |bound| bound.nil? || bound.is_a?(Integer) }
          raise RaxError.new("ArgumentError", "bad value for range (RAX Script ranges are of Integers)")
        end

        Range.new(first, last, node.exclude_end?)
      end

      # -- variables ----------------------------------------------------------

      def operator_write(node)
        name = node.name.name
        @locals[name] = invoke(@locals[name], node.binary_operator.name, [evaluate(node.value)], node)
      end

      def or_write(node)
        name = node.name.name
        @locals[name] || (@locals[name] = evaluate(node.value))
      end

      def and_write(node)
        name = node.name.name
        @locals[name] && (@locals[name] = evaluate(node.value))
      end

      def multi_write(node)
        raise InternalError, "multiple assignment with a splat" if node.rest || !node.rights.empty?

        value = evaluate(node.value)
        items = value.is_a?(Array) ? value : [value]
        node.lefts.each_with_index do |target, i|
          raise InternalError, "multiple assignment target #{target.type}" unless target.is_a?(Prism::LocalVariableTargetNode)

          @locals[target.name.name] = items[i]
        end
        value
      end

      # -- control flow -------------------------------------------------------

      def conditional(predicate, statements, otherwise, when_truthy)
        if (evaluate(predicate) ? true : false) == when_truthy
          evaluate_opt(statements)
        else
          evaluate_opt(otherwise)
        end
      end

      def case_when(node)
        subject_given = !node.predicate.nil?
        subject = evaluate_opt(node.predicate)
        node.conditions.each do |clause|
          clause.conditions.each do |condition|
            pattern = evaluate(condition)
            matched = subject_given ? case_equal?(pattern, subject) : pattern
            return evaluate_opt(clause.statements) if matched
          end
        end
        evaluate_opt(node.else_clause)
      end

      def case_equal?(pattern, subject)
        if pattern.is_a?(Range)
          subject.is_a?(Numeric) && pattern.cover?(subject)
        elsif pattern.is_a?(Regexp)
          subject.is_a?(String) && native { pattern.match?(subject) }
        else
          native_equal?(pattern, subject)
        end
      end

      def loop_while(node, while_truthy)
        first = node.begin_modifier?
        while first || (evaluate(node.predicate) ? true : false) == while_truthy
          first = false
          begin
            evaluate_opt(node.statements)
          rescue NextSignal
            next
          end
        end
        nil
      rescue BreakSignal => e
        e.value
      end

      def jump_value(arguments)
        return nil unless arguments

        values = arguments.arguments.map { |argument| evaluate(argument) }
        values.length == 1 ? values[0] : admit(values)
      end

      def begin_block(node)
        result =
          begin
            value =
              begin
                evaluate_opt(node.statements)
              rescue RaxError => e
                clause = node.rescue_clause && matching_clause(node.rescue_clause, e)
                raise unless clause

                rescued = true
                bind_error(clause.reference, e)
                evaluate_opt(clause.statements)
              end
            node.else_clause && !rescued ? evaluate(node.else_clause) : value
          rescue RaxError, ControlFlow
            evaluate_opt(node.ensure_clause&.statements)
            raise
          end
        evaluate_opt(node.ensure_clause&.statements)
        result
      end

      def matching_clause(clause, error)
        while clause
          patterns = clause.exceptions.empty? ? ["StandardError"] : clause.exceptions.map { |e| Parser.constant_name(e) }
          return clause if patterns.any? { |pattern| Script.error_class_match?(error.rax_class, pattern) }

          clause = clause.subsequent
        end
        nil
      end

      def bind_error(reference, error)
        return unless reference
        raise InternalError, "rescue target #{reference.type}" unless reference.is_a?(Prism::LocalVariableTargetNode)

        @locals[reference.name.name] = ErrorValue.new(class_name: error.rax_class, message: error.message.dup.freeze)
      end

      def rescue_modifier(node)
        evaluate(node.expression)
      rescue RaxError => e
        raise unless Script.error_class_match?(e.rax_class, "StandardError")

        evaluate(node.rescue_expression)
      end

      # -- calls --------------------------------------------------------------

      # A block given to a method: a BlockNode, or &:name (symbol).
      Block = Data.define(:node, :symbol)

      # An error class named in raise; never a RAX value.
      ClassRef = Data.define(:name)

      def call(node)
        if node.receiver.nil?
          return concurrently(node) if node.name == :concurrently && node.block.is_a?(Prism::BlockNode)
          raise Unsupported.new("`#{node.name}` does not take a block", line: node.location.start_line) if node.block
          return raise_call(node) if node.name == :raise

          return function_call(node)
        end

        receiver = evaluate(node.receiver)
        return nil if node.safe_navigation? && receiver.nil?

        invoke(receiver, node.name.name, arguments(node.arguments), node, block_of(node))
      end

      def block_of(node)
        case node.block
        when nil then nil
        when Prism::BlockArgumentNode then Block.new(node: nil, symbol: node.block.expression.unescaped)
        else Block.new(node: node.block, symbol: nil)
        end
      end

      def arguments(node)
        return [] unless node

        node.arguments.map { |argument| evaluate(argument) }
      end

      def function_call(node)
        name = node.name.name
        if @tools.key?(name) && node.arguments.nil?
          tool = @tools[name]
          return Cap.new(name: name.dup.freeze, target: tool.target)
        end
        return kernel_function(name, arguments(node.arguments)) if KERNEL_FUNCTIONS.include?(name)

        function = @functions[name]
        return call_function(function, node) if function

        if Methods::FUNCTIONS.include?(name) && !node.variable_call?
          args = arguments(node.arguments)
          case name
          when "format", "sprintf"
            raise RaxError.new("ArgumentError", "too few arguments") if args.empty?

            return admit(Format.call(args[0], args.drop(1), @limits))
          when "Integer"
            return conversion(Kernel.instance_method(:Integer), args, 1..2)
          when "Float"
            return conversion(Kernel.instance_method(:Float), args, 1..1)
          end
        end
        suggestions = suggest(name, @locals.keys + Methods::FUNCTIONS + KERNEL_FUNCTIONS + @tools.keys + @functions.keys)
        if node.variable_call?
          raise RaxError.new("NameError", "undefined local variable or method '#{name}' for main", suggestions: suggestions)
        end

        raise RaxError.new("NoMethodError", "undefined method '#{name}' for main", suggestions: suggestions)
      end

      def conversion(unbound, args, arity)
        unless arity.cover?(args.length)
          raise RaxError.new("ArgumentError", "wrong number of arguments (given #{args.length}, expected #{arity_text(arity)})")
        end

        value = args[0]
        unless value.is_a?(String) || value.is_a?(Integer) || value.is_a?(Float)
          raise RaxError.new("TypeError", "can't convert #{describe_class(value)} into a number")
        end

        Methods.over!("an Integer of digits", value.bytesize * 4, @limits.max_int_bits) if value.is_a?(String)
        admit(native { unbound.bind_call(self, *args) })
      end

      # DidYouMean over names of reasonable length only: its cost grows with
      # the product of the lengths.
      def suggest(name, candidates)
        return [] if name.bytesize > SUGGEST_MAX

        dictionary = candidates.select { |c| c.bytesize <= SUGGEST_MAX }.first(SUGGEST_DICTIONARY)
        DidYouMean::SpellChecker.new(dictionary: dictionary).correct(name).map(&:to_s)
      end
      SUGGEST_MAX = 64
      SUGGEST_DICTIONARY = 500

      def raise_call(node)
        args = arguments_for_raise(node.arguments)
        case args
        in [] then raise RaxError.new("RuntimeError", "unhandled exception")
        in [String => message] then raise RaxError.new("RuntimeError", message)
        in [ErrorValue => error] then raise RaxError.new(error.class_name, error.message)
        in [ClassRef => ref] then raise RaxError.new(ref.name, ref.name)
        in [ClassRef => ref, String => message] then raise RaxError.new(ref.name, message)
        else raise RaxError.new("TypeError", "exception class/object expected")
        end
      end

      def arguments_for_raise(node)
        return [] unless node

        node.arguments.map do |argument|
          case argument
          when Prism::ConstantReadNode, Prism::ConstantPathNode then ClassRef.new(Parser.constant_name(argument))
          else evaluate(argument)
          end
        end
      end

      def invoke(receiver, name, args, node, block = nil)
        return capability_call(receiver, name, args, block) if receiver.is_a?(Cap) && !Methods::GENERIC.include?(name)

        if block.nil?
          case name
          when "==" then return native_equal?(receiver, args.fetch(0)) if args.length == 1
          when "!=" then return !native_equal?(receiver, args.fetch(0)) if args.length == 1
          when "!" then return !receiver if args.empty?
          when "nil?" then return receiver.nil? if args.empty?
          when "inspect" then return admit(Display.inspect(receiver, max_bytes: @limits.max_string_bytes, max_depth: @limits.max_value_depth)) if args.empty?
          when "to_s" then return admit(Display.to_s(receiver, max_bytes: @limits.max_string_bytes, max_depth: @limits.max_value_depth)) if args.empty?
          when "message" then return receiver.message.dup if receiver.is_a?(ErrorValue) && args.empty?
          end
          generic_arity!(name, args) if Methods::GENERIC.include?(name) && !(name == "to_s" && receiver.is_a?(Integer))
        end

        entry = Methods.table_for(receiver)[name]
        unless entry
          suggestions = suggest(name, Methods.names_for(receiver))
          raise RaxError.new("NoMethodError", "undefined method '#{name}' for #{describe(receiver)}", suggestions: suggestions)
        end
        unless entry.arity.cover?(args.length)
          raise RaxError.new("ArgumentError", "wrong number of arguments (given #{args.length}, expected #{arity_text(entry.arity)})")
        end
        if block && entry.block == :none
          raise RaxError.new("ArgumentError", "#{name} does not take a block in RAX Script")
        end
        raise RaxError.new("ArgumentError", "#{name} needs a block in RAX Script") if block.nil? && entry.block == :required

        missed = hash_key_miss(receiver, name, args, block)
        return missed[0] if missed

        charge(cost(entry, receiver, args))
        weigh!(receiver, *args) if entry.deep
        native { entry.bound&.call(receiver, args, @limits) }
        return custom(entry.custom, receiver, args, block, node) if entry.custom

        result =
          if block
            ruby_block = ruby_block(block, entry)
            begin
              native { entry.unbound.bind_call(receiver, *args, &ruby_block) }
            rescue BreakSignal => e
              e.value
            end
          else
            native do
              value = entry.unbound.bind_call(receiver, *args)
              entry.block == :enum ? enumerator_to_a(value) : value
            end
          end
        # A method that returns its receiver (<<, push, merge!) made nothing new
        # but what its bound allowed.
        admit(result, fresh: !entry.existing && !result.equal?(receiver))
      end

      # Hash lookups with a key that cannot be a RAX Hash key miss at once,
      # without hashing it or letting Ruby inspect it into a KeyError.
      KEY_METHODS = %w[[] fetch key? has_key? include? member? delete dig values_at slice except store []=].freeze

      def hash_key_miss(receiver, name, args, block)
        return unless receiver.is_a?(Hash) && KEY_METHODS.include?(name)

        keys = %w[fetch dig store []=].include?(name) ? [args[0]] : args
        return if keys.all? { |key| Script.hash_key?(key) }

        case name
        when "fetch"
          return [args[1]] if args.length == 2
          return [call_block(block, [keys[0]])] if block

          raise RaxError.new("KeyError", "key not found: #{Display.inspect(keys[0], max_bytes: 200, max_depth: 4, truncate: true)}")
        when "key?", "has_key?", "include?", "member?" then [false]
        when "values_at" then [args.map { |key| Script.hash_key?(key) ? receiver[key] : nil }]
        when "slice" then [receiver.slice(*args.select { |key| Script.hash_key?(key) })]
        when "except" then [receiver.except(*args.select { |key| Script.hash_key?(key) })]
        when "store", "[]=" then nil
        else [nil]
        end
      end

      def enumerator_to_a(enumerator)
        size = enumerator.size
        unless size.is_a?(Integer) && size <= @limits.max_collection_length
          raise BudgetExceeded, "an enumeration of #{size.inspect} elements beyond the limit of #{@limits.max_collection_length}"
        end

        enumerator.to_a
      end

      def cost(entry, receiver, args)
        return 1 if entry.cost == :const

        size = args.sum { |arg| size_of(arg) } + size_of(receiver)
        entry.cost == :nlogn && size > 1 ? size * Math.log2(size).ceil : size + 1
      end

      def size_of(value)
        case value
        when Array, Hash then value.length
        when String then value.bytesize / 64
        else 0
        end
      end

      # -- blocks -------------------------------------------------------------

      # The Ruby block handed to a core method. It only ever runs the RAX
      # block; its arguments are checked as values, and results the method
      # compares or turns into text are weighed or rendered here.
      def ruby_block(block, entry)
        Proc.new do |*args|
          args.each { |arg| admit(arg, fresh: false) }
          value = call_block(block, args)
          weigh!(value) if entry.weigh_block
          entry.block_string ? Display.to_s(value, max_bytes: @limits.max_string_bytes, max_depth: @limits.max_value_depth) : value
        end
      end

      def call_block(block, args)
        charge(1)
        return invoke(args[0], block.symbol, args.drop(1), nil) if block.symbol

        node = block.node
        names = node.locals.map(&:name)
        saved = names.to_h { |name| [name, @locals.key?(name) ? [@locals[name]] : nil] }
        begin
          bind_parameters(node.parameters&.parameters, args)
          evaluate_opt(node.body)
        rescue NextSignal => e
          e.value
        ensure
          saved.each { |name, old| old ? @locals[name] = old[0] : @locals.delete(name) }
        end
      end

      # Ruby's proc rules: several parameters and one Array argument spread
      # the Array; missing arguments are nil, extra ones are dropped.
      def bind_parameters(parameters, args)
        return unless parameters

        targets = parameters.requireds
        args = args[0] if targets.length > 1 && args.length == 1 && args[0].is_a?(Array)
        targets.each_with_index { |target, i| bind_target(target, args[i]) }
      end

      def bind_target(target, value)
        case target
        when Prism::RequiredParameterNode then @locals[target.name.name] = value
        when Prism::MultiTargetNode
          items = value.is_a?(Array) ? value : [value]
          target.lefts.each_with_index { |inner, i| bind_target(inner, items[i]) }
        else raise InternalError, "block parameter #{target.type}"
        end
      end

      # Each element as the block sees it: Array elements, Hash pairs,
      # Integers of a Range (an endless Range goes on until a budget stops it).
      def each_element(receiver)
        case receiver
        when Array
          i = 0
          while i < receiver.length
            yield receiver[i]
            i += 1
          end
        when Hash then receiver.each_pair { |key, value| yield [key, value] }
        when Range
          raise RaxError.new("TypeError", "can't iterate from NilClass") if receiver.begin.nil?

          i = receiver.begin
          last = receiver.end
          while last.nil? || (receiver.exclude_end? ? i < last : i <= last)
            yield i
            i += 1
          end
        end
      end

      # -- functions (design 5.3) ---------------------------------------------

      RESERVED_FUNCTIONS = %w[raise concurrently].freeze

      def define_function(node)
        name = node.name.name
        if KERNEL_FUNCTIONS.include?(name) || Methods::FUNCTIONS.include?(name) || RESERVED_FUNCTIONS.include?(name) ||
           @tools.key?(name)
          raise RaxError.new("ArgumentError", "`#{name}` is a built-in name; choose another name for the function")
        end
        if !@functions.key?(name) && @functions.length >= @limits.max_functions
          raise BudgetExceeded, "more than #{@limits.max_functions} functions"
        end

        source = admit(node.slice.dup)
        signature = "#{name}(#{node.parameters&.slice})"
        @functions[name] = Func.new(name: name.dup.freeze, signature: signature.freeze, source: source.freeze)
        name.to_sym
      end

      # A call runs the function's own parse of its source in a fresh scope:
      # it sees its parameters and nothing of the caller's variables.
      def call_function(function, node)
        definition, regexps = function_definition(function)
        args = arguments(node.arguments)
        keywords = node.arguments&.arguments&.last.is_a?(Prism::KeywordHashNode) ? args.pop : nil
        saved = [@locals, @regexps]
        @locals = {}
        @regexps = regexps
        begin
          bind_function_parameters(function, definition.parameters, args, keywords)
          evaluate_opt(definition.body)
        rescue ReturnSignal => e
          e.value
        rescue BreakSignal, NextSignal
          raise RaxError.new("LocalJumpError", "break or next outside a loop or block in #{function.name}")
        ensure
          @locals, @regexps = saved
        end
      end

      def function_definition(function)
        @parsed_functions[function.source] ||= begin
          charge(1 + (function.source.bytesize / 64))
          parsed = Parser.parse(function.source, locals: [], limits: @limits)
          statements = parsed.program.statements.body
          definition = statements.first
          unless statements.length == 1 && definition.is_a?(Prism::DefNode) && definition.name.name == function.name
            raise InternalError, "the source of function #{function.name} is not its def"
          end

          [definition, parsed.regexps]
        end
      end

      def bind_function_parameters(function, parameters, args, keywords)
        requireds = parameters&.requireds || []
        optionals = parameters&.optionals || []
        keyword_params = parameters&.keywords || []
        if keywords && keyword_params.empty?
          args << keywords
          keywords = nil
        end
        unless args.length.between?(requireds.length, requireds.length + optionals.length)
          expected = optionals.empty? ? requireds.length.to_s : "#{requireds.length}..#{requireds.length + optionals.length}"
          raise RaxError.new("ArgumentError", "wrong number of arguments to #{function.name} (given #{args.length}, " \
                                              "expected #{expected})")
        end

        requireds.each_with_index { |param, i| @locals[param.name.name] = args[i] }
        optionals.each_with_index do |param, i|
          position = requireds.length + i
          @locals[param.name.name] = position < args.length ? args[position] : evaluate(param.value)
        end
        bind_keywords(function, keyword_params, keywords || {})
      end

      def bind_keywords(function, params, given)
        names = params.map { |param| param.name.name }
        unknown = given.keys.reject { |key| key.is_a?(Symbol) && names.include?(key.name) }
        unless unknown.empty?
          raise RaxError.new("ArgumentError", "unknown keyword#{"s" if unknown.length > 1}: " \
                                              "#{unknown.map { |k| Display.inspect(k, max_bytes: 40, max_depth: 1, truncate: true) }.join(", ")} " \
                                              "for #{function.name}")
        end

        missing = params.select { |param| param.is_a?(Prism::RequiredKeywordParameterNode) && !given.key?(param.name) }
        unless missing.empty?
          raise RaxError.new("ArgumentError", "missing keyword#{"s" if missing.length > 1}: " \
                                              "#{missing.map { |p| ":#{p.name}" }.join(", ")} for #{function.name}")
        end

        params.each do |param|
          @locals[param.name.name] = given.key?(param.name) ? given[param.name] : evaluate(param.value)
        end
      end

      # -- capabilities, output, finish! and concurrently (design 5.4, 4.5) ---

      KERNEL_FUNCTIONS = %w[puts print p caps help finish!].freeze

      def kernel_function(name, args)
        case name
        when "puts"
          args.empty? ? emit("\n") : args.each { |arg| puts_value(arg, 0) }
          nil
        when "print"
          args.each { |arg| emit(text_of(arg)) }
          nil
        when "p"
          args.each { |arg| emit("#{Display.inspect(arg, max_bytes: @limits.max_string_bytes, max_depth: @limits.max_value_depth)}\n") }
          args.length <= 1 ? args[0] : admit(args)
        when "caps"
          function_arity!(name, args, 0..0)
          admit(@tools.keys.sort.map(&:dup))
        when "help"
          function_arity!(name, args, 1..1)
          admit(help(args[0]))
        when "finish!"
          function_arity!(name, args, 0..1)
          raise FinishSignal, args[0]
        end
      end

      def function_arity!(name, args, arity)
        return if arity.cover?(args.length)

        raise RaxError.new("ArgumentError", "wrong number of arguments to #{name} (given #{args.length}, expected #{arity_text(arity)})")
      end

      # puts as Ruby does it: Arrays one element per line, nil as an empty line.
      def puts_value(value, depth)
        raise BudgetExceeded, "a value nested deeper than #{@limits.max_value_depth}" if depth > @limits.max_value_depth

        if value.is_a?(Array)
          return emit("\n") if value.empty? && depth.zero?

          value.each { |item| puts_value(item, depth + 1) }
        else
          text = text_of(value)
          emit(text.end_with?("\n") ? text : "#{text}\n")
        end
      end

      def text_of(value)
        Display.to_s(value, max_bytes: @limits.max_string_bytes, max_depth: @limits.max_value_depth)
      end

      # Output is kept up to max_output_bytes and then cut (the observation
      # says so); writing it costs steps by size.
      def emit(text)
        charge(1 + (text.bytesize / 64))
        room = @limits.max_output_bytes - @output.bytesize
        if text.bytesize > room
          @output << text.byteslice(0, [room, 0].max).scrub("")
          @output_truncated = true
        else
          @output << text
        end
      end

      def help(subject)
        name = subject.is_a?(Cap) ? subject.name : subject
        tool = name.is_a?(String) && @tools[name]
        unless tool
          raise RaxError.new("ArgumentError", "help takes a capability or its name (granted: #{@tools.keys.sort.join(", ")})")
        end

        lines = tool.specs.sort.map { |method, spec| "#{name}.#{spec.signature(method)}" }
        lines.join("\n")
      end

      def capability_call(cap, name, args, block)
        raise RaxError.new("ArgumentError", "capability methods do not take a block") if block

        tool = @tools[cap.name]
        unless tool&.specs&.key?(name)
          suggestions = suggest(name, tool ? tool.specs.keys : [])
          raise RaxError.new("NoMethodError", "undefined method '#{name}' for capability #{cap.name}", suggestions: suggestions)
        end

        perform_effect(Effect.new(target: cap.target, method: name, args: args))
      end

      def perform_effect(effect)
        @effects += 1
        Methods.over!("effects per turn", @effects, @limits.max_effects)
        if Thread.current[CHILD_KEY]
          return result_value(Fiber.yield([:child_effect, effect]))
        end

        admit(timed_effect { Rax.perform(effect) })
      rescue Rax::Denied => e
        raise RaxError.new("Rax::Denied", e.message)
      rescue Rax::EffectError => e
        raise RaxError.new("Rax::EffectError", e.message)
      rescue Rax::NotInTask
        raise InternalError, "a capability was called outside a task of the effect handler"
      end

      def result_value(result)
        case result.status
        when :ok then admit(result.value)
        when :denied then raise RaxError.new("Rax::Denied", result.error)
        else raise RaxError.new("Rax::EffectError", result.error)
        end
      end

      # concurrently { ...; [a.get(1), b.get(2)] }: each element of the final
      # Array literal runs in its own child Fiber. A child that reaches an
      # effect yields here; when every child waits or is done, the effects
      # go to the handler as one batch from the task Fiber, and the children
      # resume in their order. Nothing depends on timing.
      def concurrently(node)
        raise RaxError.new("ArgumentError", "concurrently cannot be nested") if Thread.current[CHILD_KEY]

        block = node.block
        body = block.body&.body || []
        last = body.last
        unless last.is_a?(Prism::ArrayNode) && block.parameters.nil? && node.arguments.nil?
          raise RaxError.new("ArgumentError", "concurrently takes a block without parameters that ends in an Array literal")
        end

        with_block_scope(block) do
          body[0...-1].each { |statement| evaluate(statement) }
          admit(run_children(last.elements))
        end
      end

      def run_children(elements)
        children = elements.map do |element|
          Fiber.new do
            Thread.current[CHILD_KEY] = true
            [:done, evaluate(element)]
          end
        end
        states = children.map(&:resume)
        loop do
          waiting = states.each_index.select { |i| states[i][0] == :child_effect }
          break if waiting.empty?

          results = timed_effect { Rax.perform_batch(waiting.map { |i| states[i][1] }, waiting) }
          waiting.each_with_index { |i, j| states[i] = children[i].resume(results[j]) }
        end
        states.map { |state| state[1] }
      rescue Rax::NotInTask
        raise InternalError, "concurrently was called outside a task of the effect handler"
      end

      def with_block_scope(block_node)
        names = block_node.locals.map(&:name)
        saved = names.to_h { |name| [name, @locals.key?(name) ? [@locals[name]] : nil] }
        yield
      ensure
        saved&.each { |name, old| old ? @locals[name] = old[0] : @locals.delete(name) }
      end

      # -- methods written here -------------------------------------------------

      def custom(kind, receiver, args, block, node)
        case kind
        when :inject then inject(receiver, args, block, node)
        when :sum then sum(receiver, args, block, node)
        when :count then count(receiver, args, block)
        when :join then admit(join(receiver, args[0]))
        when :flatten then flatten(receiver, args)
        when :array_times
          args[0].is_a?(String) ? admit(join(receiver, args[0])) : array_times(receiver, args)
        when :string_format then admit(Format.call(receiver, args[0].is_a?(Array) ? args[0] : [args[0]], @limits))
        when :match then match(receiver, args[0])
        else raise InternalError, "no custom method #{kind}"
        end
      rescue BreakSignal => e
        raise unless block

        e.value
      end

      # inject/reduce: with a Symbol the method is looked up in the tables
      # like any call, never sent by name.
      def inject(receiver, args, block, node)
        symbol = args.last if args.last.is_a?(Symbol) && (block.nil? || args.length == 2)
        initial = symbol ? args[0...-1] : args
        if symbol.nil? && block.nil?
          raise RaxError.new("ArgumentError", "inject needs a block or a Symbol")
        end

        has_memo = !initial.empty?
        memo = initial[0]
        each_element(receiver) do |element|
          charge(1)
          if has_memo
            memo = symbol ? invoke(memo, symbol.name, [element], node) : call_block(block, [memo, element])
          else
            memo = element
            has_memo = true
          end
        end
        memo
      end

      # sum keeps Ruby's result: numbers are added by Ruby's own sum (which
      # compensates Float error); anything else is added with +, through the
      # tables, so its size is bounded at every step.
      def sum(receiver, args, block, node)
        if receiver.is_a?(Range) && receiver.end.nil?
          raise RaxError.new("RangeError", "cannot sum an endless range")
        end

        initial = args.empty? ? 0 : args[0]
        if receiver.is_a?(Range) && block.nil? && receiver.begin.is_a?(Integer) && initial.is_a?(Numeric)
          return admit(native { Range.instance_method(:sum).bind_call(receiver, initial) })
        end

        items = []
        each_element(receiver) do |element|
          charge(1)
          items << (block ? call_block(block, [element]) : element)
          Methods.over!("an Array of length", items.length, @limits.max_collection_length)
        end
        if initial.is_a?(Numeric) && items.all? { |item| item.is_a?(Integer) || item.is_a?(Float) }
          return admit(native { Array.instance_method(:sum).bind_call(items, initial) })
        end

        items.reduce(initial) { |memo, item| invoke(memo, "+", [item], node) }
      end

      def count(receiver, args, block)
        if block
          n = 0
          each_element(receiver) { |element| n += 1 if call_block(block, [element]) }
          return n
        end
        if args.empty?
          return receiver.length unless receiver.is_a?(Range)
          return Float::INFINITY if receiver.end.nil?

          return admit(native { receiver.size })
        end
        return native { receiver.count(args[0]) } unless receiver.is_a?(Range)

        args[0].is_a?(Integer) && receiver.cover?(args[0]) && !receiver.begin.nil? ? 1 : 0
      end

      # Array#join, as Ruby joins (nested Arrays recursively, to_s of the
      # rest), with the size bounded as it grows.
      def join(array, separator)
        unless separator.nil? || separator.is_a?(String)
          raise RaxError.new("TypeError", "no implicit conversion of #{describe_class(separator)} into String")
        end

        out = +""
        open = {}.compare_by_identity
        append = lambda do |items, depth|
          raise RaxError.new("ArgumentError", "recursive array join") if open.key?(items)
          raise BudgetExceeded, "value nested deeper than #{@limits.max_value_depth}" if depth > @limits.max_value_depth

          open[items] = true
          items.each_with_index do |item, i|
            charge(1)
            piece = item.is_a?(Array) ? nil : Display.to_s(item, max_bytes: @limits.max_string_bytes, max_depth: @limits.max_value_depth)
            out << separator.to_s if i.positive?
            if piece
              Methods.over!("a String of bytes", out.bytesize + piece.bytesize, @limits.max_string_bytes)
              out << piece
            else
              append.call(item, depth + 1)
            end
            Methods.over!("a String of bytes", out.bytesize, @limits.max_string_bytes)
          end
          open.delete(items)
        end
        append.call(array, 1)
        out
      end

      def flatten(array, args)
        level = args[0]
        Methods.integer_arg!(level, "the level") unless level.nil?
        leaves = weigh!(array)
        Methods.over!("an Array of length", leaves, @limits.max_collection_length)
        admit(native { args.empty? ? array.flatten : array.flatten(level) })
      end

      def array_times(array, args)
        Methods::ARRAY_TIMES.call(array, args, @limits)
        admit(native { array * args[0] })
      end

      # match returns the groups as a Hash: 0 for the whole match, 1.. for
      # the groups and Symbols for named groups (a MatchData is not a RAX
      # value).
      def match(receiver, pattern)
        data = native { receiver.match(pattern) }
        return nil unless data

        result = {}
        data.to_a.each_with_index { |text, i| result[i] = text }
        data.names.each { |name| result[name.to_sym] = data[name] }
        admit(result)
      end

      # -- equality and weight --------------------------------------------------

      def native_equal?(a, b)
        weigh!(a, b)
        native { a == b }
      end

      # Counts the elements of the given values as a tree (a value shared
      # twice counts twice) and their nesting, before an operation that
      # compares or hashes them: on shared nesting those operations take
      # exponential time, and on deep nesting they recurse in C. Both caps
      # are deterministic. The count is charged as steps. Returns the count.
      def weigh!(*values)
        count = 0
        stack = []
        values.each { |value| stack << [value, 1] if value.is_a?(Array) || value.is_a?(Hash) }
        until stack.empty?
          value, depth = stack.pop
          if depth > @limits.max_value_depth
            raise BudgetExceeded, "a value nested deeper than #{@limits.max_value_depth}"
          end

          count += value.length
          if count > @limits.max_value_nodes
            raise BudgetExceeded, "a value of more than #{@limits.max_value_nodes} elements (counting shared ones each time)"
          end

          (value.is_a?(Hash) ? value.each_value : value.each).each do |item|
            stack << [item, depth + 1] if item.is_a?(Array) || item.is_a?(Hash)
          end
        end
        charge(count)
        count
      end

      def generic_arity!(name, args)
        expected = %w[== !=].include?(name) ? 1 : 0
        raise RaxError.new("ArgumentError", "wrong number of arguments (given #{args.length}, expected #{expected})")
      end

      def describe(value)
        case value
        when nil then "nil"
        when true then "true"
        when false then "false"
        else "an instance of #{describe_class(value)}"
        end
      end

      def describe_class(value)
        value.is_a?(ErrorValue) ? value.class_name : value.class.name
      end

      def arity_text(range)
        range.min == range.max ? range.min.to_s : "#{range.min}..#{range.max}"
      end

      # Runs a core method. Its Ruby errors become RAX errors; a regexp
      # timeout or a stack overflow ends the turn (design 5.4, 5.6).
      def native
        yield
      rescue Regexp::TimeoutError
        raise BudgetExceeded, "a regular expression ran past its timeout"
      rescue SystemStackError
        raise BudgetExceeded, "a value is nested too deeply for this operation"
      rescue StandardError => e
        raise Script.rax_error_for(e)
      end

      def charge(steps)
        @steps += steps
        raise BudgetExceeded, "step budget of #{@limits.max_steps} exceeded" if @steps > @limits.max_steps
        return unless @limits.max_wall_ms && (@steps & 1023).zero?

        if (now - @started - @effect_seconds) * 1000 > @limits.max_wall_ms
          raise BudgetExceeded, "wall time of #{@limits.max_wall_ms} ms exceeded"
        end
      end

      def now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def timed_effect
        return yield unless @timed

        started = now
        begin
          yield
        ensure
          @effect_seconds += now - started
          if @limits.max_effect_ms && @effect_seconds * 1000 > @limits.max_effect_ms
            raise BudgetExceeded, "effect time of #{@limits.max_effect_ms} ms exceeded"
          end
        end
      end

      def index_operator_write(node)
        receiver = evaluate(node.receiver)
        index = arguments(node.arguments)
        current = invoke(receiver, "[]", index, node)
        updated = invoke(current, node.binary_operator.name, [evaluate(node.value)], node)
        invoke(receiver, "[]=", index + [updated], node)
        updated
      end

      def index_logical_write(node, kind)
        receiver = evaluate(node.receiver)
        index = arguments(node.arguments)
        current = invoke(receiver, "[]", index, node)
        return current if kind == :or ? current : !current

        updated = evaluate(node.value)
        invoke(receiver, "[]=", index + [updated], node)
        updated
      end

      # -- values -------------------------------------------------------------

      def check_hash_key!(key)
        return if Script.hash_key?(key)

        raise RaxError.new("TypeError", "a Hash key must be nil, true, false, an Integer, a Float, a String or a Symbol")
      end

      # Checks a value entering the environment against the value rules of
      # design 5.2 and returns it. A fresh value (a literal, or a result that
      # is not an existing element) is charged to the allocated-bytes budget
      # by its logical size.
      def admit(value, fresh: true)
        size =
          case value
          when nil, true, false, Float, Symbol, ErrorValue, Regexp, Cap
            raise InternalError, "a #{value.class} as a Regexp" if value.is_a?(Regexp) && !value.instance_of?(Regexp)

            8
          when Integer
            Methods.over!("an Integer of bits", value.bit_length, @limits.max_int_bits)
            8 + (value.bit_length / 8)
          when String
            raise InternalError, "a #{value.class} as a String" unless value.instance_of?(String)
            unless value.encoding == Encoding::UTF_8 && value.valid_encoding?
              raise RaxError.new("EncodingError", "a String must be valid UTF-8")
            end

            Methods.over!("a String of bytes", value.bytesize, @limits.max_string_bytes)
            8 + value.bytesize
          when Array
            raise InternalError, "a #{value.class} as an Array" unless value.instance_of?(Array)

            Methods.over!("an Array of length", value.length, @limits.max_collection_length)
            8 + (8 * value.length)
          when Hash
            raise InternalError, "a #{value.class} as a Hash" unless value.instance_of?(Hash)
            raise InternalError, "a Hash with a default" unless value.default.nil? && value.default_proc.nil?
            raise InternalError, "a compare_by_identity Hash" if value.compare_by_identity?

            Methods.over!("a Hash of size", value.length, @limits.max_collection_length)
            value.each_key { |key| check_hash_key!(key) } if fresh
            8 + (16 * value.length)
          when Range
            raise InternalError, "a non-Integer Range" unless [value.begin, value.end].all? { |b| b.nil? || b.is_a?(Integer) }

            8
          else
            raise InternalError, "a core method returned a #{value.class}"
          end
        if fresh
          @alloc += size
          Methods.over!("allocated bytes", @alloc, @limits.max_alloc_bytes)
        end
        value
      end
    end
  end
end
