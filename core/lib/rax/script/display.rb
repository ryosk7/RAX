# frozen_string_literal: true

module Rax
  module Script
    # inspect and to_s of RAX values, as Ruby prints them, written here so
    # that output size and nesting are bounded (design 5.4) and cycles print
    # as Ruby prints them ([...], {...}).
    class Display
      SIMPLE_SYMBOL_KEY = /\A[\p{Alpha}_][\p{Alnum}_]*[?!]?\z/
      MAX_NESTING = 200

      # With truncate: true the text is cut at max_bytes instead of raising
      # (for error messages).
      def self.inspect(value, max_bytes:, max_depth: MAX_NESTING, truncate: false)
        new(max_bytes, max_depth).inspect_value(value)
      rescue BudgetExceeded
        raise unless truncate

        "#{new(max_bytes * 2, max_depth).partial(value, max_bytes)}..."
      end

      def self.to_s(value, max_bytes:, max_depth: MAX_NESTING)
        case value
        when String then value.dup
        when Symbol then value.name.dup
        when nil then +""
        when Range then "#{value.begin}#{value.exclude_end? ? "..." : ".."}#{value.end}"
        when ErrorValue then value.message.dup
        when Regexp then value.to_s
        when Cap then value.inspect
        else inspect(value, max_bytes: max_bytes, max_depth: max_depth)
        end
      end

      def initialize(max_bytes, max_depth = MAX_NESTING)
        @max_bytes = max_bytes
        @max_depth = max_depth
        @out = +""
        @open = {}.compare_by_identity
        @depth = 0
      end

      def inspect_value(value)
        write(value)
        @out
      end

      def partial(value, limit)
        write(value)
        @out
      rescue BudgetExceeded
        @out.byteslice(0, limit).scrub("")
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
        when ErrorValue, Regexp, Cap then emit(value.inspect)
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
        raise BudgetExceeded, "value nested deeper than #{@max_depth}" if @depth >= @max_depth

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
