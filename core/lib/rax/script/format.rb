# frozen_string_literal: true

module Rax
  module Script
    # format / sprintf / String#% (design 5.4): the directives are parsed
    # here, the result size is bounded before Kernel#format runs, and %s
    # arguments are turned into text through Display, so Ruby never calls
    # to_s on a value and no directive reaches inspect (%p is not offered).
    module Format
      DIRECTIVE = /%(?<flags>[-+ 0#]*)(?<width>[0-9]+)?(?:\.(?<precision>[0-9]+))?(?<conversion>[sdiuxXobBfeEgG%])/
      NUMERIC = %w[d i u x X o b B].freeze
      FLOAT = %w[f e E g G].freeze

      def self.call(format, args, limits)
        raise RaxError.new("TypeError", "the format must be a String") unless format.is_a?(String)

        converted = []
        size = format.bytesize
        position = 0
        index = 0
        while (found = format.index("%", position))
          match = DIRECTIVE.match(format, found)
          unless match && match.begin(0) == found
            directive = format[found, 2].to_s
            raise RaxError.new("ArgumentError", "unsupported format directive #{directive} in RAX Script " \
                                                "(supported: %s %d %i %x %X %o %b %B %f %e %E %g %G %%, with flags, width and precision)")
          end
          position = match.end(0)
          conversion = match[:conversion]
          width = match[:width].to_i
          precision = match[:precision].to_i
          Methods.over!("a format width or precision", [width, precision].max, limits.max_string_bytes)
          next size += 1 if conversion == "%"

          raise RaxError.new("ArgumentError", "too few arguments") if index >= args.length

          arg = args[index]
          index += 1
          piece =
            case conversion
            when "s"
              text = Display.to_s(arg, max_bytes: limits.max_string_bytes)
              converted << text
              text.bytesize
            when *NUMERIC
              unless arg.is_a?(Integer) || arg.is_a?(Float)
                raise RaxError.new("TypeError", "%#{conversion} takes an Integer or a Float")
              end

              converted << arg
              arg.is_a?(Integer) ? arg.bit_length + 2 : 1100
            when *FLOAT
              raise RaxError.new("TypeError", "%#{conversion} takes an Integer or a Float") unless arg.is_a?(Integer) || arg.is_a?(Float)

              converted << arg
              330 + precision
            end
          size += [width, piece + precision].max + 8
          Methods.over!("a String of bytes", size, limits.max_string_bytes)
        end
        raise RaxError.new("ArgumentError", "too many arguments for format string") if index < args.length

        Kernel.format(format, *converted)
      end
    end
  end
end
