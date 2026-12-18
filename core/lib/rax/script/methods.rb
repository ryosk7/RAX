# frozen_string_literal: true

module Rax
  module Script
    # The core method tables (design 5.4). An entry is Ruby's own method,
    # taken from the core class once at load time as an UnboundMethod and
    # called with bind_call on a receiver of exactly that class; a snippet's
    # method name is only a key into these tables. Methods whose Ruby form
    # is unsafe or unbounded (inject with a Symbol, join, sum, flatten, count
    # on a Range, format) are implemented by the interpreter instead
    # (custom:).
    module Methods
      # unbound: the UnboundMethod, or nil for a custom method
      # arity:   the Range of argument counts
      # block:   :none | :required | :optional | :enum (without a block the
      #          Enumerator is turned into an Array, after a size check)
      # bound:   ->(receiver, args, limits) raising BudgetExceeded before the
      #          call when the result could exceed a cap
      # deep:    the method compares or hashes elements, so the receiver and
      #          arguments are weighed first (shared nesting can make that
      #          exponential)
      # existing: the result is an existing element, not a new value, so it
      #          is not charged to the allocated-bytes budget
      # weigh_block: block results are compared or hashed, so each is weighed
      # block_string: a block result becomes text (gsub), through Display
      # custom: a Symbol naming the interpreter's implementation
      # cost:    :const | :linear | :nlogn, charged as steps by receiver size
      Entry = Data.define(:unbound, :arity, :block, :bound, :deep, :existing, :weigh_block, :block_string, :custom,
                          :cost)

      def self.entry(klass, name, arity, block: :none, bound: nil, deep: false, existing: false, weigh_block: false,
                     block_string: false, custom: nil, cost: :linear)
        unbound = custom ? nil : klass.instance_method(name)
        Entry.new(unbound: unbound, arity: arity, block: block, bound: bound, deep: deep, existing: existing,
                  weigh_block: weigh_block, block_string: block_string, custom: custom, cost: cost)
      end

      def self.over!(what, size, limit)
        raise BudgetExceeded, "#{what} of #{size} beyond the limit of #{limit}" if size > limit
      end

      def self.integer_arg!(value, what)
        raise RaxError.new("TypeError", "#{what} must be an Integer") unless value.is_a?(Integer)
      end

      # -- bounds -------------------------------------------------------------

      INT_PRODUCT = lambda do |receiver, args, limits|
        other = args[0]
        if receiver.is_a?(Integer) && other.is_a?(Integer)
          over!("an Integer result of bits", receiver.bit_length + other.bit_length, limits.max_int_bits)
        end
      end

      POWER = lambda do |receiver, args, limits|
        exponent = args[0]
        if exponent.is_a?(Integer)
          if receiver.is_a?(Integer) && exponent.negative?
            raise RaxError.new("ArgumentError", "a negative Integer exponent makes a Rational; use a Float base")
          end
          if receiver.is_a?(Integer) && receiver.abs > 1
            over!("an Integer result of bits", receiver.bit_length * exponent, limits.max_int_bits)
          end
        elsif exponent.is_a?(Float) && receiver.negative? && exponent != exponent.round
          raise RaxError.new("ArgumentError", "a negative base with a fractional exponent makes a Complex")
        end
      end

      SHIFT_LEFT = lambda do |receiver, args, limits|
        integer_arg!(args[0], "the shift")
        over!("an Integer result of bits", receiver.bit_length + args[0], limits.max_int_bits) if args[0].positive?
      end

      SHIFT_RIGHT = lambda do |receiver, args, limits|
        integer_arg!(args[0], "the shift")
        over!("an Integer result of bits", receiver.bit_length - args[0], limits.max_int_bits) if args[0].negative?
      end

      MOD_POWER = lambda do |receiver, args, limits|
        args.each { |a| integer_arg!(a, "pow's arguments") } if args.length == 2
        if args.length == 1
          POWER.call(receiver, args, limits)
        else
          raise RaxError.new("ArgumentError", "pow with a modulus takes a non-negative exponent") if args[0].negative?
        end
      end

      DIGITS = lambda do |receiver, args, limits|
        integer_arg!(args[0], "the base") if args[0]
        raise RaxError.new("ArgumentError", "digits of a negative number") if receiver.negative?
        raise RaxError.new("ArgumentError", "the base must be at least 2") if args[0] && args[0] < 2

        over!("an Array of length", receiver.bit_length + 1, limits.max_collection_length)
      end

      INT_TO_S = lambda do |_receiver, args, _limits|
        integer_arg!(args[0], "the base")
      end

      def self.string_size(value)
        value.is_a?(String) ? value.bytesize : 4
      end

      STRING_SUM = lambda do |receiver, args, limits|
        over!("a String of bytes", receiver.bytesize + args.sum { |a| string_size(a) }, limits.max_string_bytes)
      end

      STRING_TIMES = lambda do |receiver, args, limits|
        integer_arg!(args[0], "the count")
        over!("a String of bytes", receiver.bytesize * [args[0], 0].max, limits.max_string_bytes)
      end

      STRING_GROWTH = lambda do |receiver, _args, limits|
        over!("a String of bytes", receiver.bytesize * 3, limits.max_string_bytes)
      end

      STRING_WIDTH = lambda do |receiver, args, limits|
        integer_arg!(args[0], "the width")
        pad = args[1].is_a?(String) ? [args[1].bytesize, 1].max : 1
        over!("a String of bytes", receiver.bytesize + (args[0] * pad), limits.max_string_bytes)
      end

      STRING_TO_I = lambda do |receiver, _args, limits|
        over!("an Integer of digits", receiver.bytesize * 4, limits.max_int_bits)
      end

      STRING_PIECES = lambda do |receiver, _args, limits|
        over!("an Array of length", receiver.length, limits.max_collection_length)
      end

      STRING_TR = lambda do |receiver, args, limits|
        widest = args.map { |a| a.is_a?(String) ? a.bytesize : 0 }.max || 0
        over!("a String of bytes", receiver.bytesize * [widest, 4].min.clamp(1, 4), limits.max_string_bytes)
      end

      # sub/gsub with a String replacement: every match can be replaced by
      # the replacement, whose \0..\9 and \k<name> copy at most the whole
      # receiver each.
      SUBSTITUTE = lambda do |receiver, args, limits|
        replacement = args[1]
        return unless replacement.is_a?(String)

        references = replacement.scan(/\\(?:\d|k<[^>]*>|&|`|')/).length
        per_match = replacement.bytesize + (references * receiver.bytesize)
        over!("a String of bytes", receiver.bytesize + ((receiver.length + 1) * per_match), limits.max_string_bytes)
      end

      ARRAY_SUM = lambda do |receiver, args, limits|
        total = receiver.length + args.sum { |a| a.is_a?(Array) ? a.length : 0 }
        over!("an Array of length", total, limits.max_collection_length)
      end

      ARRAY_TIMES = lambda do |receiver, args, limits|
        return unless args[0].is_a?(Integer)

        over!("an Array of length", receiver.length * [args[0], 0].max, limits.max_collection_length)
      end

      ARRAY_PRODUCT = lambda do |receiver, args, limits|
        sizes = args.map { |a| a.is_a?(Array) ? a.length : 1 }
        over!("an Array of length", sizes.reduce(receiver.length, :*), limits.max_collection_length)
        over!("an Array of length", sizes.reduce(receiver.length, :*) * (args.length + 1), limits.max_collection_length * 8)
      end

      MORE_ITEMS = lambda do |receiver, args, limits|
        over!("a collection of length", receiver.length + args.length, limits.max_collection_length)
      end

      ARRAY_INSERT = lambda do |receiver, args, limits|
        integer_arg!(args[0], "the index")
        over!("an Array of length", [receiver.length, args[0].abs].max + args.length, limits.max_collection_length)
      end

      ARRAY_STORE = lambda do |receiver, args, limits|
        index = args[0]
        raise RaxError.new("TypeError", "Array#[]= in RAX Script takes an Integer index") unless index.is_a?(Integer)

        over!("an Array of length", index + 1, limits.max_collection_length) if index >= receiver.length
      end

      COUNT_ARG = lambda do |receiver, args, limits|
        integer_arg!(args[0], "the count") if args[0]
        over!("an Array of length", args[0], limits.max_collection_length) if args[0] && args[0] > receiver.length
      end

      SLICE_SIZE = lambda do |_receiver, args, _limits|
        integer_arg!(args[0], "the slice size")
        raise RaxError.new("ArgumentError", "invalid slice size") unless args[0].positive?
      end

      HASH_STORE = lambda do |receiver, args, limits|
        unless Script.hash_key?(args[0])
          raise RaxError.new("TypeError", "a Hash key must be nil, true, false, an Integer, a Float, a String or a Symbol")
        end

        over!("a Hash of size", receiver.length + 1, limits.max_collection_length) unless receiver.key?(args[0])
      end

      HASH_MERGE = lambda do |receiver, args, limits|
        total = receiver.length + args.sum { |a| a.is_a?(Hash) ? a.length : 0 }
        over!("a Hash of size", total, limits.max_collection_length)
      end

      RANGE_SIZE = lambda do |receiver, _args, limits|
        unless receiver.begin.is_a?(Integer) && receiver.end.is_a?(Integer)
          raise RaxError.new("RangeError", "cannot convert an endless or beginless range to an array")
        end

        over!("an Array of length", receiver.size, limits.max_collection_length)
      end

      RANGE_FIRST = lambda do |receiver, args, limits|
        integer_arg!(args[0], "the count") if args[0]
        over!("an Array of length", args[0], limits.max_collection_length) if args[0]
        RANGE_SIZE.call(receiver, [], limits) if args[0] && receiver.begin.nil?
      end

      RANGE_LAST = lambda do |receiver, args, limits|
        integer_arg!(args[0], "the count") if args[0]
        raise RaxError.new("RangeError", "cannot get the last element of endless range") if receiver.end.nil?
        over!("an Array of length", args[0], limits.max_collection_length) if args[0]
      end

      # -- tables -------------------------------------------------------------

      def self.numeric(klass)
        table = {}
        %i[+ - / % < <= > >= <=> divmod fdiv].each { |name| table[name.to_s] = entry(klass, name, 1..1, cost: :const) }
        %i[-@ +@ abs zero? positive? negative? to_f to_i integer? finite? infinite?].each do |name|
          table[name.to_s] = entry(klass, name, 0..0, cost: :const)
        end
        table["*"] = entry(klass, :*, 1..1, bound: INT_PRODUCT, cost: :const)
        table["**"] = entry(klass, :**, 1..1, bound: POWER, cost: :const)
        table["between?"] = entry(klass, :between?, 2..2, cost: :const)
        table["clamp"] = entry(klass, :clamp, 1..2, cost: :const)
        %i[round floor ceil truncate].each { |name| table[name.to_s] = entry(klass, name, 0..1, cost: :const) }
        table
      end

      INTEGER = numeric(Integer).merge(
        "even?" => entry(Integer, :even?, 0..0, cost: :const), "odd?" => entry(Integer, :odd?, 0..0, cost: :const),
        "succ" => entry(Integer, :succ, 0..0, cost: :const), "pred" => entry(Integer, :pred, 0..0, cost: :const),
        "pow" => entry(Integer, :pow, 1..2, bound: MOD_POWER, cost: :const),
        "<<" => entry(Integer, :<<, 1..1, bound: SHIFT_LEFT, cost: :const),
        ">>" => entry(Integer, :>>, 1..1, bound: SHIFT_RIGHT, cost: :const),
        "&" => entry(Integer, :&, 1..1, cost: :const), "|" => entry(Integer, :|, 1..1, cost: :const),
        "^" => entry(Integer, :^, 1..1, cost: :const), "~" => entry(Integer, :~, 0..0, cost: :const),
        "gcd" => entry(Integer, :gcd, 1..1, cost: :const), "lcm" => entry(Integer, :lcm, 1..1, bound: INT_PRODUCT, cost: :const),
        "bit_length" => entry(Integer, :bit_length, 0..0, cost: :const),
        "digits" => entry(Integer, :digits, 0..1, bound: DIGITS, cost: :const),
        "to_s" => entry(Integer, :to_s, 1..1, bound: INT_TO_S, cost: :const),
        "times" => entry(Integer, :times, 0..0, block: :required),
        "upto" => entry(Integer, :upto, 1..1, block: :required),
        "downto" => entry(Integer, :downto, 1..1, block: :required),
      ).freeze

      FLOAT = numeric(Float).merge(
        "nan?" => entry(Float, :nan?, 0..0, cost: :const),
      ).freeze

      STRING = {
        "+" => entry(String, :+, 1..1, bound: STRING_SUM),
        "<<" => entry(String, :<<, 1..1, bound: STRING_SUM),
        "concat" => entry(String, :concat, 0..8, bound: STRING_SUM),
        "*" => entry(String, :*, 1..1, bound: STRING_TIMES),
        "%" => entry(String, :%, 1..1, custom: :string_format),
        "length" => entry(String, :length, 0..0), "size" => entry(String, :size, 0..0),
        "bytesize" => entry(String, :bytesize, 0..0, cost: :const), "empty?" => entry(String, :empty?, 0..0, cost: :const),
        "include?" => entry(String, :include?, 1..1), "start_with?" => entry(String, :start_with?, 1..4),
        "end_with?" => entry(String, :end_with?, 1..4),
        "index" => entry(String, :index, 1..2), "rindex" => entry(String, :rindex, 1..2),
        "[]" => entry(String, :[], 1..2), "slice" => entry(String, :slice, 1..2),
        "upcase" => entry(String, :upcase, 0..0, bound: STRING_GROWTH),
        "downcase" => entry(String, :downcase, 0..0, bound: STRING_GROWTH),
        "capitalize" => entry(String, :capitalize, 0..0, bound: STRING_GROWTH),
        "swapcase" => entry(String, :swapcase, 0..0, bound: STRING_GROWTH),
        "strip" => entry(String, :strip, 0..0), "lstrip" => entry(String, :lstrip, 0..0),
        "rstrip" => entry(String, :rstrip, 0..0), "chomp" => entry(String, :chomp, 0..1),
        "chop" => entry(String, :chop, 0..0), "reverse" => entry(String, :reverse, 0..0),
        "squeeze" => entry(String, :squeeze, 0..1), "delete" => entry(String, :delete, 1..1),
        "count" => entry(String, :count, 1..1), "tr" => entry(String, :tr, 2..2, bound: STRING_TR),
        "center" => entry(String, :center, 1..2, bound: STRING_WIDTH),
        "ljust" => entry(String, :ljust, 1..2, bound: STRING_WIDTH),
        "rjust" => entry(String, :rjust, 1..2, bound: STRING_WIDTH),
        "chars" => entry(String, :chars, 0..0, bound: STRING_PIECES),
        "lines" => entry(String, :lines, 0..0, bound: STRING_PIECES),
        "split" => entry(String, :split, 0..2, bound: STRING_PIECES),
        "each_char" => entry(String, :each_char, 0..0, block: :required),
        "each_line" => entry(String, :each_line, 0..0, block: :required),
        "to_i" => entry(String, :to_i, 0..1, bound: STRING_TO_I), "to_f" => entry(String, :to_f, 0..0),
        "ord" => entry(String, :ord, 0..0, cost: :const), "dup" => entry(String, :dup, 0..0),
        "match?" => entry(String, :match?, 1..1), "=~" => entry(String, :=~, 1..1),
        "match" => entry(String, :match, 1..1, custom: :match),
        "scan" => entry(String, :scan, 1..1, bound: STRING_PIECES),
        "sub" => entry(String, :sub, 1..2, block: :optional, bound: SUBSTITUTE, block_string: true),
        "gsub" => entry(String, :gsub, 1..2, block: :optional, bound: SUBSTITUTE, block_string: true),
        "casecmp" => entry(String, :casecmp, 1..1), "casecmp?" => entry(String, :casecmp?, 1..1),
        "<" => entry(String, :<, 1..1), "<=" => entry(String, :<=, 1..1), ">" => entry(String, :>, 1..1),
        ">=" => entry(String, :>=, 1..1), "<=>" => entry(String, :<=>, 1..1),
      }.freeze

      SYMBOL = {
        "length" => entry(Symbol, :length, 0..0, cost: :const), "size" => entry(Symbol, :size, 0..0, cost: :const),
        "<=>" => entry(Symbol, :<=>, 1..1, cost: :const), "start_with?" => entry(Symbol, :start_with?, 1..4),
        "end_with?" => entry(Symbol, :end_with?, 1..4), "empty?" => entry(Symbol, :empty?, 0..0, cost: :const),
      }.freeze

      # Iterators shared by Array, Hash and Range (Enumerable's methods with
      # a block).
      def self.iterators(klass)
        table = {
          "each" => entry(klass, :each, 0..0, block: :required),
          "each_with_index" => entry(klass, :each_with_index, 0..0, block: :enum),
          "each_with_object" => entry(klass, :each_with_object, 1..1, block: :required),
          "each_slice" => entry(klass, :each_slice, 1..1, block: :enum, bound: SLICE_SIZE),
          "map" => entry(klass, :map, 0..0, block: :required), "collect" => entry(klass, :collect, 0..0, block: :required),
          "flat_map" => entry(klass, :flat_map, 0..0, block: :required),
          "filter_map" => entry(klass, :filter_map, 0..0, block: :required),
          "select" => entry(klass, :select, 0..0, block: :required),
          "filter" => entry(klass, :filter, 0..0, block: :required),
          "reject" => entry(klass, :reject, 0..0, block: :required),
          "partition" => entry(klass, :partition, 0..0, block: :required),
          "find" => entry(klass, :find, 0..0, block: :required, existing: true),
          "detect" => entry(klass, :detect, 0..0, block: :required, existing: true),
          "find_index" => entry(klass, :find_index, 0..1, block: :optional, deep: true),
          "any?" => entry(klass, :any?, 0..1, block: :optional, deep: true),
          "all?" => entry(klass, :all?, 0..1, block: :optional, deep: true),
          "none?" => entry(klass, :none?, 0..1, block: :optional, deep: true),
          "sort_by" => entry(klass, :sort_by, 0..0, block: :required, weigh_block: true, cost: :nlogn),
          "min_by" => entry(klass, :min_by, 0..0, block: :required, weigh_block: true, existing: true),
          "max_by" => entry(klass, :max_by, 0..0, block: :required, weigh_block: true, existing: true),
          "group_by" => entry(klass, :group_by, 0..0, block: :required, weigh_block: true),
          "uniq" => entry(klass, :uniq, 0..0, block: :optional, weigh_block: true, deep: true),
          "inject" => entry(klass, :inject, 0..2, block: :optional, custom: :inject),
          "reduce" => entry(klass, :reduce, 0..2, block: :optional, custom: :inject),
          "sum" => entry(klass, :sum, 0..1, block: :optional, custom: :sum),
          "count" => entry(klass, :count, 0..1, block: :optional, custom: :count, deep: true),
          "tally" => entry(klass, :tally, 0..0, deep: true),
          "min" => entry(klass, :min, 0..0, deep: true, existing: true),
          "max" => entry(klass, :max, 0..0, deep: true, existing: true),
          "minmax" => entry(klass, :minmax, 0..0, deep: true),
          "to_a" => entry(klass, :to_a, 0..0),
          "zip" => entry(klass, :zip, 0..4, bound: ARRAY_PRODUCT),
          "include?" => entry(klass, :include?, 1..1, deep: true),
        }
        table["member?"] = table["include?"]
        table
      end

      ARRAY = iterators(Array).merge(
        "[]" => entry(Array, :[], 1..2, existing: true), "slice" => entry(Array, :slice, 1..2, existing: true),
        "at" => entry(Array, :at, 1..1, existing: true, cost: :const),
        "dig" => entry(Array, :dig, 1..8, existing: true, cost: :const),
        "fetch" => entry(Array, :fetch, 1..2, existing: true, cost: :const),
        "[]=" => entry(Array, :[]=, 2..2, bound: ARRAY_STORE, cost: :const),
        "<<" => entry(Array, :<<, 1..1, bound: MORE_ITEMS, cost: :const),
        "push" => entry(Array, :push, 0..16, bound: MORE_ITEMS, cost: :const),
        "append" => entry(Array, :append, 0..16, bound: MORE_ITEMS, cost: :const),
        "unshift" => entry(Array, :unshift, 0..16, bound: MORE_ITEMS),
        "prepend" => entry(Array, :prepend, 0..16, bound: MORE_ITEMS),
        "insert" => entry(Array, :insert, 1..16, bound: ARRAY_INSERT),
        "concat" => entry(Array, :concat, 0..8, bound: ARRAY_SUM),
        "pop" => entry(Array, :pop, 0..0, existing: true, cost: :const),
        "shift" => entry(Array, :shift, 0..0, existing: true),
        "delete_at" => entry(Array, :delete_at, 1..1, existing: true),
        "delete" => entry(Array, :delete, 1..1, deep: true, existing: true),
        "delete_if" => entry(Array, :delete_if, 0..0, block: :required),
        "select!" => entry(Array, :select!, 0..0, block: :required),
        "reject!" => entry(Array, :reject!, 0..0, block: :required),
        "map!" => entry(Array, :map!, 0..0, block: :required),
        # Added after S9 (E30): the model reached for the in-place sorts.
        "sort!" => entry(Array, :sort!, 0..0, block: :optional, deep: true, cost: :nlogn),
        "sort_by!" => entry(Array, :sort_by!, 0..0, block: :required, weigh_block: true, cost: :nlogn),
        "reverse!" => entry(Array, :reverse!, 0..0),
        "clear" => entry(Array, :clear, 0..0, cost: :const),
        "first" => entry(Array, :first, 0..1, bound: COUNT_ARG, existing: true, cost: :const),
        "last" => entry(Array, :last, 0..1, bound: COUNT_ARG, existing: true, cost: :const),
        "take" => entry(Array, :take, 1..1, bound: COUNT_ARG), "drop" => entry(Array, :drop, 1..1),
        "take_while" => entry(Array, :take_while, 0..0, block: :required),
        "drop_while" => entry(Array, :drop_while, 0..0, block: :required),
        "length" => entry(Array, :length, 0..0, cost: :const), "size" => entry(Array, :size, 0..0, cost: :const),
        "empty?" => entry(Array, :empty?, 0..0, cost: :const),
        "index" => entry(Array, :index, 0..1, block: :optional, deep: true),
        "rindex" => entry(Array, :rindex, 0..1, block: :optional, deep: true),
        "+" => entry(Array, :+, 1..1, bound: ARRAY_SUM), "-" => entry(Array, :-, 1..1, deep: true),
        "&" => entry(Array, :&, 1..1, deep: true), "|" => entry(Array, :|, 1..1, bound: ARRAY_SUM, deep: true),
        "*" => entry(Array, :*, 1..1, custom: :array_times),
        "join" => entry(Array, :join, 0..1, custom: :join),
        "flatten" => entry(Array, :flatten, 0..1, custom: :flatten),
        "reverse" => entry(Array, :reverse, 0..0), "rotate" => entry(Array, :rotate, 0..1),
        "sort" => entry(Array, :sort, 0..0, block: :optional, deep: true, cost: :nlogn),
        "compact" => entry(Array, :compact, 0..0), "transpose" => entry(Array, :transpose, 0..0),
        "product" => entry(Array, :product, 0..3, bound: ARRAY_PRODUCT),
        "to_h" => entry(Array, :to_h, 0..0),
        "sum" => entry(Array, :sum, 0..1, block: :optional, custom: :sum),
        "dup" => entry(Array, :dup, 0..0),
      ).freeze

      HASH = iterators(Hash).merge(
        "[]" => entry(Hash, :[], 1..1, existing: true, cost: :const),
        "[]=" => entry(Hash, :[]=, 2..2, bound: HASH_STORE, cost: :const),
        "store" => entry(Hash, :store, 2..2, bound: HASH_STORE, cost: :const),
        "fetch" => entry(Hash, :fetch, 1..2, block: :optional, existing: true, cost: :const),
        "dig" => entry(Hash, :dig, 1..8, existing: true, cost: :const),
        "key?" => entry(Hash, :key?, 1..1, cost: :const), "has_key?" => entry(Hash, :has_key?, 1..1, cost: :const),
        "value?" => entry(Hash, :value?, 1..1, deep: true), "has_value?" => entry(Hash, :has_value?, 1..1, deep: true),
        "key" => entry(Hash, :key, 1..1, deep: true),
        "keys" => entry(Hash, :keys, 0..0), "values" => entry(Hash, :values, 0..0),
        "values_at" => entry(Hash, :values_at, 0..16),
        "length" => entry(Hash, :length, 0..0, cost: :const), "size" => entry(Hash, :size, 0..0, cost: :const),
        "empty?" => entry(Hash, :empty?, 0..0, cost: :const),
        "delete" => entry(Hash, :delete, 1..1, existing: true, cost: :const),
        "delete_if" => entry(Hash, :delete_if, 0..0, block: :required),
        "select!" => entry(Hash, :select!, 0..0, block: :required),
        "reject!" => entry(Hash, :reject!, 0..0, block: :required),
        "keep_if" => entry(Hash, :keep_if, 0..0, block: :required),
        "merge" => entry(Hash, :merge, 0..4, block: :optional, bound: HASH_MERGE),
        "merge!" => entry(Hash, :merge!, 0..4, block: :optional, bound: HASH_MERGE),
        "update" => entry(Hash, :update, 0..4, block: :optional, bound: HASH_MERGE),
        "each_pair" => entry(Hash, :each_pair, 0..0, block: :required),
        "each_key" => entry(Hash, :each_key, 0..0, block: :required),
        "each_value" => entry(Hash, :each_value, 0..0, block: :required),
        "transform_values" => entry(Hash, :transform_values, 0..0, block: :required),
        "transform_keys" => entry(Hash, :transform_keys, 0..0, block: :required, weigh_block: true),
        "to_h" => entry(Hash, :to_h, 0..0, block: :optional, weigh_block: true),
        "sort" => entry(Hash, :sort, 0..0, deep: true, cost: :nlogn),
        "invert" => entry(Hash, :invert, 0..0), "compact" => entry(Hash, :compact, 0..0),
        "slice" => entry(Hash, :slice, 0..16), "except" => entry(Hash, :except, 0..16),
        "clear" => entry(Hash, :clear, 0..0, cost: :const),
        "first" => entry(Hash, :first, 0..1, bound: COUNT_ARG),
        "dup" => entry(Hash, :dup, 0..0),
      ).freeze

      # Range drops the iterators that would loop in C over a huge or endless
      # Range without calling a block; find_index, any?, all? and none? need
      # a block.
      RANGE = iterators(Range).except("tally", "uniq", "sort_by", "group_by", "zip").merge(
        "find_index" => entry(Range, :find_index, 0..0, block: :required),
        "any?" => entry(Range, :any?, 0..0, block: :required),
        "all?" => entry(Range, :all?, 0..0, block: :required),
        "none?" => entry(Range, :none?, 0..0, block: :required),
        "to_a" => entry(Range, :to_a, 0..0, bound: RANGE_SIZE),
        "size" => entry(Range, :size, 0..0, cost: :const), "count" => entry(Range, :count, 0..1, block: :optional, custom: :count),
        "include?" => entry(Range, :include?, 1..1, cost: :const), "member?" => entry(Range, :member?, 1..1, cost: :const),
        "cover?" => entry(Range, :cover?, 1..1, cost: :const),
        "begin" => entry(Range, :begin, 0..0, cost: :const), "end" => entry(Range, :end, 0..0, cost: :const),
        "exclude_end?" => entry(Range, :exclude_end?, 0..0, cost: :const),
        "first" => entry(Range, :first, 0..1, bound: RANGE_FIRST, cost: :const),
        "last" => entry(Range, :last, 0..1, bound: RANGE_LAST, cost: :const),
        "min" => entry(Range, :min, 0..0, cost: :const), "max" => entry(Range, :max, 0..0, cost: :const),
        "minmax" => entry(Range, :minmax, 0..0, cost: :const),
        "sum" => entry(Range, :sum, 0..1, block: :optional, custom: :sum),
        "step" => entry(Range, :step, 1..1, block: :required),
      ).freeze

      REGEXP = {
        "match?" => entry(Regexp, :match?, 1..1), "=~" => entry(Regexp, :=~, 1..1),
        "match" => entry(Regexp, :match, 1..1, custom: :match),
        "source" => entry(Regexp, :source, 0..0, cost: :const),
      }.freeze

      TABLES = {
        Integer => INTEGER, Float => FLOAT, String => STRING, Symbol => SYMBOL, Array => ARRAY, Hash => HASH,
        Range => RANGE, Regexp => REGEXP, NilClass => {}.freeze, TrueClass => {}.freeze, FalseClass => {}.freeze,
      }.freeze

      # Methods every value has, implemented by the interpreter.
      GENERIC = %w[== != ! nil? inspect to_s].freeze

      # Functions without a receiver (design 5.4).
      FUNCTIONS = %w[raise format sprintf Integer Float].freeze

      def self.table_for(value)
        TABLES[value.class] || {}
      end

      def self.names_for(value)
        names = table_for(value).keys + GENERIC
        names << "message" if value.is_a?(ErrorValue)
        names
      end
    end
  end
end
