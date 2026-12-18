# frozen_string_literal: true

module Rax
  module Script
    # The core method tables (design 5.4). An entry is Ruby's own method,
    # taken from the core class once at load time as an UnboundMethod and
    # called with bind_call on a receiver of exactly that class; a snippet's
    # method name is only a key into these tables. Every entry declares its
    # arity and, when the result can outgrow its inputs, a bound checked
    # before the call. core/S4 has the small set below; core/S5 completes the
    # tables (iterators, regexps, format, the allocated-bytes budget).
    module Methods
      # bound: ->(receiver, args, limits) { raise BudgetExceeded if too big }
      # post: ->(result) { result with fresh values } for results that can
      #       carry Hash keys (frozen Strings)
      Entry = Data.define(:unbound, :arity, :bound, :post)

      def self.entry(klass, name, arity, bound: nil, post: nil)
        Entry.new(unbound: klass.instance_method(name), arity: arity, bound: bound, post: post)
      end

      def self.over!(what, size, limit)
        raise BudgetExceeded, "#{what} of #{size} beyond the limit of #{limit}" if size > limit
      end

      INT_PRODUCT = lambda do |receiver, args, limits|
        other = args[0]
        if receiver.is_a?(Integer) && other.is_a?(Integer)
          over!("an Integer result", receiver.bit_length + other.bit_length, limits.max_int_bits)
        end
      end

      STRING_SUM = lambda do |receiver, args, limits|
        other = args[0]
        size = other.is_a?(String) ? other.bytesize : 4
        over!("a String of bytes", receiver.bytesize + size, limits.max_string_bytes)
      end

      STRING_GROWTH = lambda do |receiver, _args, limits|
        over!("a String of bytes", receiver.bytesize * 3, limits.max_string_bytes)
      end

      STRING_TO_I = lambda do |receiver, _args, limits|
        over!("an Integer of digits", receiver.bytesize * 4, limits.max_int_bits)
      end

      ARRAY_SUM = lambda do |receiver, args, limits|
        other = args[0]
        over!("an Array of length", receiver.length + other.length, limits.max_collection_length) if other.is_a?(Array)
      end

      ONE_MORE = lambda do |receiver, _args, limits|
        over!("a collection of length", receiver.length + 1, limits.max_collection_length)
      end

      ARRAY_STORE = lambda do |receiver, args, limits|
        index = args[0]
        raise RaxError.new("TypeError", "Array#[]= in RAX Script takes an Integer index") unless index.is_a?(Integer)

        over!("an Array of length", index + 1, limits.max_collection_length) if index >= receiver.length
      end

      HASH_STORE = lambda do |receiver, args, limits|
        unless Script.hash_key?(args[0])
          raise RaxError.new("TypeError", "a Hash key must be nil, true, false, an Integer, a Float, a String or a Symbol")
        end

        over!("a Hash of size", receiver.length + 1, limits.max_collection_length) unless receiver.key?(args[0])
      end

      HASH_MERGE = lambda do |receiver, args, limits|
        other = args[0]
        over!("a Hash of size", receiver.length + other.length, limits.max_collection_length) if other.is_a?(Hash)
      end

      RANGE_TO_A = lambda do |receiver, _args, limits|
        size = receiver.size
        over!("an Array of length", size, limits.max_collection_length) if size.is_a?(Numeric) && size.finite?
        raise RaxError.new("RangeError", "cannot convert endless range to an array") unless receiver.end
      end

      FRESH_KEYS = ->(keys) { keys.map { |k| k.is_a?(String) ? k.dup : k } }

      def self.numeric(klass)
        table = {}
        %i[+ - / % < <= > >= <=>].each { |name| table[name.to_s] = entry(klass, name, 1..1) }
        %i[-@ +@ abs zero? to_f to_i].each { |name| table[name.to_s] = entry(klass, name, 0..0) }
        table["*"] = entry(klass, :*, 1..1, bound: INT_PRODUCT)
        table
      end

      TABLES = {
        Integer => numeric(Integer).merge(
          "even?" => entry(Integer, :even?, 0..0), "odd?" => entry(Integer, :odd?, 0..0),
          "succ" => entry(Integer, :succ, 0..0), "pred" => entry(Integer, :pred, 0..0),
        ),
        Float => numeric(Float).merge(
          "round" => entry(Float, :round, 0..1), "floor" => entry(Float, :floor, 0..1), "ceil" => entry(Float, :ceil, 0..1),
          "nan?" => entry(Float, :nan?, 0..0), "finite?" => entry(Float, :finite?, 0..0),
        ),
        String => {
          "+" => entry(String, :+, 1..1, bound: STRING_SUM),
          "<<" => entry(String, :<<, 1..1, bound: STRING_SUM),
          "length" => entry(String, :length, 0..0), "size" => entry(String, :size, 0..0),
          "bytesize" => entry(String, :bytesize, 0..0), "empty?" => entry(String, :empty?, 0..0),
          "include?" => entry(String, :include?, 1..1), "start_with?" => entry(String, :start_with?, 1..1),
          "end_with?" => entry(String, :end_with?, 1..1),
          "upcase" => entry(String, :upcase, 0..0, bound: STRING_GROWTH),
          "downcase" => entry(String, :downcase, 0..0, bound: STRING_GROWTH),
          "strip" => entry(String, :strip, 0..0),
          "to_i" => entry(String, :to_i, 0..0, bound: STRING_TO_I), "to_f" => entry(String, :to_f, 0..0),
          "<" => entry(String, :<, 1..1), "<=" => entry(String, :<=, 1..1), ">" => entry(String, :>, 1..1),
          ">=" => entry(String, :>=, 1..1), "<=>" => entry(String, :<=>, 1..1),
        },
        Symbol => {
          "length" => entry(Symbol, :length, 0..0), "size" => entry(Symbol, :size, 0..0),
          "<=>" => entry(Symbol, :<=>, 1..1),
        },
        Array => {
          "[]" => entry(Array, :[], 1..2), "[]=" => entry(Array, :[]=, 2..2, bound: ARRAY_STORE),
          "<<" => entry(Array, :<<, 1..1, bound: ONE_MORE), "push" => entry(Array, :push, 1..1, bound: ONE_MORE),
          "pop" => entry(Array, :pop, 0..0), "shift" => entry(Array, :shift, 0..0),
          "first" => entry(Array, :first, 0..0), "last" => entry(Array, :last, 0..0),
          "length" => entry(Array, :length, 0..0), "size" => entry(Array, :size, 0..0),
          "empty?" => entry(Array, :empty?, 0..0), "include?" => entry(Array, :include?, 1..1),
          "+" => entry(Array, :+, 1..1, bound: ARRAY_SUM),
        },
        Hash => {
          "[]" => entry(Hash, :[], 1..1), "[]=" => entry(Hash, :[]=, 2..2, bound: HASH_STORE),
          "fetch" => entry(Hash, :fetch, 1..2), "key?" => entry(Hash, :key?, 1..1),
          "delete" => entry(Hash, :delete, 1..1),
          "keys" => entry(Hash, :keys, 0..0, post: FRESH_KEYS), "values" => entry(Hash, :values, 0..0),
          "length" => entry(Hash, :length, 0..0), "size" => entry(Hash, :size, 0..0),
          "empty?" => entry(Hash, :empty?, 0..0),
          "merge" => entry(Hash, :merge, 1..1, bound: HASH_MERGE),
        },
        Range => {
          "to_a" => entry(Range, :to_a, 0..0, bound: RANGE_TO_A), "size" => entry(Range, :size, 0..0),
          "include?" => entry(Range, :include?, 1..1), "begin" => entry(Range, :begin, 0..0),
          "end" => entry(Range, :end, 0..0),
        },
        NilClass => {},
        TrueClass => {},
        FalseClass => {},
      }.transform_values(&:freeze).freeze

      # Methods every value has, implemented by the interpreter.
      GENERIC = %w[== != ! nil? inspect to_s].freeze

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
