# frozen_string_literal: true

module Rax
  # Canonical JSON for the trusted core.
  #
  # The core hashes, MACs and compares values across replays (payload_mac,
  # idem_key, the journal hash chain, replay matching; design §7.4), so the
  # same value must always produce the same bytes, independent of the Ruby
  # or json gem version (RA C1). This module therefore implements the
  # serialisation itself and never delegates to JSON.generate, to_json or
  # the json gem.
  #
  # The rules are RFC 8785 (JSON Canonicalization Scheme) with one
  # deliberate difference, fixed by the design: object members are sorted
  # by the UTF-8 byte sequence of the key, not by UTF-16 code units. The
  # two orders differ only for characters above U+FFFF versus
  # U+E000-U+FFFF.
  #
  # Accepted input: nested Hash/Array of String, Integer, finite Float,
  # true, false and nil, with String object keys. Everything else raises
  # Error; nothing is coerced or rounded.
  module CanonicalJSON
    class Error < ArgumentError; end

    # Error messages are bounded and never run code of the value being
    # rejected (no inspect/to_s of arbitrary objects): the core will hand this
    # module data shaped by the guest.
    MAX_MESSAGE_BYTES = 1000
    PREVIEW_BYTES = 64

    def self.generate(value)
      out = +""
      write(value, out, "$")
      out.freeze
    end

    def self.write(value, out, path)
      case value
      when Hash then write_hash(value, out, path)
      when Array then write_array(value, out, path)
      when String then write_string(value, out, path)
      when Integer then write_integer(value, out, path)
      when Float then write_float(value, out, path)
      when true then out << "true"
      when false then out << "false"
      when nil then out << "null"
      else
        fail!(path, "unsupported value #{describe(value)}")
      end
    end
    private_class_method :write

    def self.write_hash(hash, out, path)
      hash.each_key do |key|
        unless key.is_a?(String) && (key.encoding == Encoding::UTF_8 || key.encoding == Encoding::US_ASCII) &&
            key.valid_encoding?
          fail!(path, "object key #{describe(key)} is not a valid UTF-8 String")
        end
      end
      members = hash.to_a.sort_by { |key, _| key.b }
      # A compare_by_identity Hash can hold two distinct Strings with equal
      # content; two members with one name are not canonical JSON.
      members.each_cons(2) do |(a, _), (b, _)|
        fail!(path, "duplicate object key #{describe(a)}") if a == b
      end
      out << "{"
      members.each_with_index do |(key, value), index|
        out << "," unless index.zero?
        quoted = +""
        write_string(key, quoted, path)
        out << quoted << ":"
        write(value, out, "#{path}[#{quoted}]")
      end
      out << "}"
    end
    private_class_method :write_hash

    def self.write_array(array, out, path)
      out << "["
      array.each_with_index do |value, index|
        out << "," unless index.zero?
        write(value, out, "#{path}[#{index}]")
      end
      out << "]"
    end
    private_class_method :write_array

    # ECMAScript JSON.stringify escaping: only the double quote, the
    # backslash, and the control characters below U+0020 are escaped.
    # Nothing else is: /, U+007F, U+2028, U+2029 and non-ASCII characters
    # are written as raw UTF-8.
    def self.write_string(string, out, path)
      unless (string.encoding == Encoding::UTF_8 || string.encoding == Encoding::US_ASCII) &&
          string.valid_encoding?
        fail!(path, "string #{describe(string)} is not valid UTF-8")
      end
      out << '"'
      string.each_char do |char|
        case char.ord
        when 0x22 then out << '\\"'
        when 0x5c then out << "\\\\"
        when 0x08 then out << "\\b"
        when 0x09 then out << "\\t"
        when 0x0a then out << "\\n"
        when 0x0c then out << "\\f"
        when 0x0d then out << "\\r"
        when 0x00..0x1f then out << format("\\u%04x", char.ord)
        else out << char
        end
      end
      out << '"'
    end
    private_class_method :write_string

    def self.write_integer(n, out, path)
      fail!(path, "integer #{describe(n)} does not print as a double") unless integer_qualified?(n)
      out << n.to_s
    end
    private_class_method :write_integer

    # An Integer qualifies when its plain decimal text is exactly the text
    # the nearest IEEE 754 double prints as, using this module's own Float
    # serialisation. Every integer in [-2**53, 2**53] qualifies; beyond
    # that, only the ones a double prints as themselves (for example 10**20,
    # and 18446744073709552000, what the double 2**64 prints as, but not
    # the exact 18446744073709551616). Nothing is ever rounded: the printed
    # text is the integer itself.
    def self.integer_qualified?(n)
      # |n| >= 2**1024 - 2**970 converts to Infinity ("Integer out of
      # Float range" warning, verified empirically); it can never print
      # as itself, so reject before the conversion.
      return false if n.abs >= 2**1024 - 2**970
      f = n.to_f
      return false unless f.finite?
      buf = +""
      write_float(f, buf, "$")
      buf == n.to_s
    end
    private_class_method :integer_qualified?

    def self.write_float(x, out, path)
      unless x.finite?
        fail!(path, "non-finite float #{describe(x)}")
      end
      if x.zero?
        out << "0" # also -0.0, which prints as "0" per the spec
        return
      end
      out << "-" if x.negative?
      digits, n = shortest_digits_and_exponent(x)
      write_number(digits, n, out)
    end
    private_class_method :write_float

    # The shortest round-trip digits (k) and the decimal exponent (n) of a
    # non-zero finite double: the value equals 0.d1d2...dk * 10**n.
    #
    # Ruby's Float#to_s already produces the shortest round-trip digits
    # (verified against the RFC 8785 Appendix B vectors); only its layout
    # differs from ECMAScript (for example "1.0e+20" vs "1e20"). This
    # parses that layout back into (digits, n).
    def self.shortest_digits_and_exponent(x)
      s = x.to_s
      s = s[1..] if s.start_with?("-")
      e = s.index("e")
      if e
        mantissa = s[0...e]
        exponent = s[e + 1..].to_i
        before_point = mantissa.index(".") || mantissa.length
        digits = mantissa.delete(".")
        n = exponent + before_point
      else
        before_point = s.index(".") || s.length
        digits = s.delete(".")
        n = before_point
      end
      # Normalise to 0.d1...dk * 10**n with d1 != 0 and dk != 0 (x != 0,
      # so the digits never become empty).
      while digits.start_with?("0")
        digits = digits[1..]
        n -= 1
      end
      while digits.end_with?("0")
        digits = digits[0...-1]
      end
      [digits, n]
    end
    private_class_method :shortest_digits_and_exponent

    # ECMAScript Number.prototype.toString layout (RFC 8785 §3.2.2.3) of
    # the k digits with decimal exponent n, where the value equals
    # 0.d1...dk * 10**n:
    #
    #   k <= n <= 21   digits followed by n - k zeros
    #   0 < n <= 21    digits with a point after n
    #   -6 < n <= 0    "0." then -n zeros then the digits
    #   otherwise      d[.ddd]e±(n - 1) with an explicit + or -
    def self.write_number(digits, n, out)
      k = digits.length
      if k <= n && n <= 21
        out << digits << "0" * (n - k)
      elsif 0 < n && n <= 21
        out << digits[0...n] << "." << digits[n..]
      elsif -6 < n && n <= 0
        out << "0." << "0" * (-n) << digits
      else
        out << digits[0]
        out << "." << digits[1..] if k > 1
        exp = n - 1
        out << (exp >= 0 ? "e+#{exp}" : "e#{exp}")
      end
    end
    private_class_method :write_number

    def self.fail!(path, what)
      message = "#{path}: #{what}"
      message = message.byteslice(0, MAX_MESSAGE_BYTES).scrub("") if message.bytesize > MAX_MESSAGE_BYTES
      raise Error, message
    end
    private_class_method :fail!

    # A short description of a rejected value: its class, plus a bounded
    # preview for the core scalar types. Nothing of the value runs: the class
    # is read through Kernel#class (a BasicObject has none and is named so).
    def self.describe(value)
      klass = begin
        Kernel.instance_method(:class).bind_call(value)
      rescue TypeError
        return "of BasicObject"
      end
      preview =
        case value
        when String then preview_string(value)
        when Symbol then ":" + preview_string(value.name)
        when Integer
          text = value.to_s
          text.length > PREVIEW_BYTES ? "#{text[0, PREVIEW_BYTES]}... (#{text.length} digits)" : text
        when Float then value.nan? ? "NaN" : value.to_s
        end
      preview ? "of #{klass} #{preview}" : "of #{klass}"
    end
    private_class_method :describe

    # String#dump of the first PREVIEW_BYTES bytes (dump escapes invalid
    # bytes instead of raising), with the total size when cut.
    def self.preview_string(string)
      head = string.byteslice(0, PREVIEW_BYTES)
      suffix = string.bytesize > head.bytesize ? "... (#{string.bytesize} bytes)" : ""
      head.dump + suffix
    end
    private_class_method :preview_string
  end
end
