# frozen_string_literal: true

module Rax
  module Script
    # inspect and to_s of RAX values, as Ruby prints them, written here so
    # that output size and nesting are bounded (design 5.4) and cycles print
    # as Ruby prints them ([...], {...}).
    class Display
      SIMPLE_SYMBOL_KEY = /\A[\p{Alpha}_][\p{Alnum}_]*[?!]?\z/
      MAX_NESTING = 200

      def self.inspect(value, max_bytes:)
        new(max_bytes).inspect_value(value)
      end

      def self.to_s(value, max_bytes:)
        case value
        when String then value.dup
        when Symbol then value.name.dup
        when nil then +""
        when Range
          display = new(max_bytes)
          "#{to_s(value.begin, max_bytes: max_bytes)}#{value.exclude_end? ? "..." : ".."}#{to_s(value.end, max_bytes: max_bytes)}"
            .tap { |s| display.check(s.bytesize) }
        when ErrorValue then value.message.dup
        else inspect(value, max_bytes: max_bytes)
        end
      end

      def initialize(max_bytes)
        @max_bytes = max_bytes
        @out = +""
        @open = {}.compare_by_identity
        @depth = 0
      end

      def inspect_value(value)
        write(value)
        @out
      end

      def check(extra)
        return if @out.bytesize + extra <= @max_bytes

        raise BudgetExceeded, "inspect output beyond #{@max_bytes} bytes"
      end

      private

      def emit(text)
        check(text.bytesize)
        @out << text
      end

      def write(value)
        case value
        when nil then emit("nil")
        when String then write_string(value)
        when Integer, Float, true, false, Symbol then emit(value.inspect)
        when Range
          write(value.begin) unless value.begin.nil? && !value.end.nil?
          emit(value.exclude_end? ? "..." : "..")
          write(value.end) unless value.end.nil? && !value.begin.nil?
        when Array then container(value, "[", "]", "[...]") { |e| write(e) }
        when Hash then container(value.to_a, "{", "}", "{...}", identity: value) { |pair| write_pair(*pair) }
        when ErrorValue then emit(value.inspect)
        else raise InternalError, "inspect of a #{value.class}"
        end
      end

      def write_string(string)
        # String#inspect grows a String by at most 6 times (\u{...} escapes
        # are shorter); check before computing it.
        check(string.bytesize) # the inspect is at least as long as the String
        emit(string.inspect)
      end

      def write_pair(key, value)
        if key.is_a?(Symbol)
          emit(SIMPLE_SYMBOL_KEY.match?(key.name) ? "#{key.name}: " : "#{key.name.inspect}: ")
        else
          write(key)
          emit(" => ")
        end
        write(value)
      end

      def container(items, open, close, recursive, identity: items)
        return emit(recursive) if @open.key?(identity)
        raise BudgetExceeded, "value nested deeper than #{MAX_NESTING}" if @depth >= MAX_NESTING

        @open[identity] = true
        @depth += 1
        begin
          emit(open)
          items.each_with_index do |item, i|
            emit(", ") unless i.zero?
            yield item
          end
          emit(close)
        ensure
          @depth -= 1
          @open.delete(identity)
        end
      end
    end
  end
end
