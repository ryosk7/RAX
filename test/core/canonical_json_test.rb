# frozen_string_literal: true

require "test_helper"
require "json"
require "bigdecimal"

module Rax
  class CanonicalJSONTest < Minitest::Test
    # RFC 8785 Appendix B number vectors, checked against an ECMAScript
    # engine: the IEEE 754 double's hex bits -> the text the module must
    # produce.
    RFC8785 = {
      "0000000000000000" => "0",
      "8000000000000000" => "0",
      "0000000000000001" => "5e-324",
      "7fefffffffffffff" => "1.7976931348623157e+308",
      "4340000000000000" => "9007199254740992",
      "44b52d02c7e14af6" => "1e+23",
      "444b1ae4d6e2ef50" => "1e+21",
      "3eb0c6f7a0b5ed8d" => "0.000001",
      "41b3de4355555553" => "333333333.3333332",
    }.freeze

    PROPERTY_SEED = 0xC0FFEE
    PROPERTY_COUNT = 10_000

    def test_rfc8785_number_vectors
      RFC8785.each do |bits, expected|
        x = [bits].pack("H*").unpack1("G")
        assert_equal expected, Rax::CanonicalJSON.generate(x), "bits #{bits}"
      end
    end

    def test_escaping
      # Expected outputs written out literally: the six-character \uXXXX
      # form uses lowercase hex; only the double quote, the backslash and
      # the control characters below U+0020 are escaped at all.
      cases = {
        "\u0000" => '{"a":"\u0000"}',
        "\u0001" => '{"a":"\u0001"}',
        "\u0002" => '{"a":"\u0002"}',
        "\u0003" => '{"a":"\u0003"}',
        "\u0004" => '{"a":"\u0004"}',
        "\u0005" => '{"a":"\u0005"}',
        "\u0006" => '{"a":"\u0006"}',
        "\u0007" => '{"a":"\u0007"}',
        "\u0008" => '{"a":"\b"}',
        "\u0009" => '{"a":"\t"}',
        "\u000A" => '{"a":"\n"}',
        "\u000B" => '{"a":"\u000b"}',
        "\u000C" => '{"a":"\f"}',
        "\u000D" => '{"a":"\r"}',
        "\u000E" => '{"a":"\u000e"}',
        "\u000F" => '{"a":"\u000f"}',
        "\u0010" => '{"a":"\u0010"}',
        "\u0011" => '{"a":"\u0011"}',
        "\u0012" => '{"a":"\u0012"}',
        "\u0013" => '{"a":"\u0013"}',
        "\u0014" => '{"a":"\u0014"}',
        "\u0015" => '{"a":"\u0015"}',
        "\u0016" => '{"a":"\u0016"}',
        "\u0017" => '{"a":"\u0017"}',
        "\u0018" => '{"a":"\u0018"}',
        "\u0019" => '{"a":"\u0019"}',
        "\u001A" => '{"a":"\u001a"}',
        "\u001B" => '{"a":"\u001b"}',
        "\u001C" => '{"a":"\u001c"}',
        "\u001D" => '{"a":"\u001d"}',
        "\u001E" => '{"a":"\u001e"}',
        "\u001F" => '{"a":"\u001f"}',
        '"' => '{"a":"\""}',
        "\\" => '{"a":"\\\\"}',
        # U+007F, U+2028, U+2029 and all non-ASCII characters are written
        # as raw UTF-8.
        "\u007F" => "{\"a\":\"\u007F\"}",
        "\u2028" => "{\"a\":\"\u2028\"}",
        "\u2029" => "{\"a\":\"\u2029\"}",
        "/" => '{"a":"/"}',
        "\u{1F600}" => "{\"a\":\"\u{1F600}\"}",
      }
      cases.each do |char, expected|
        assert_equal expected, Rax::CanonicalJSON.generate({ "a" => char }),
          "character #{char.inspect}"
      end
    end

    def test_key_order_by_utf8_bytes
      # U+FF61 (HALFWIDTH IDEOGRAPHIC FULL STOP) encodes as EF BD A1 and U+1F600 (grinning
      # face) as F0 9F 98 80: by UTF-8 bytes U+FF61 sorts first, but by
      # UTF-16 code units its first unit D83D < FF61, so U+1F600 sorts
      # first. The design (and this module) sort by UTF-8 bytes.
      h = { "\u{1F600}" => 1, "\u{FF61}" => 2 }
      assert_equal "{\"\u{FF61}\":2,\"\u{1F600}\":1}", Rax::CanonicalJSON.generate(h)

      # Keys sharing a prefix: "a" < "a\0" < "ab" by bytes, independent of
      # the insertion order below.
      h = { "ab" => 3, "a" => 1, "a\u0000" => 2 }
      assert_equal '{"a":1,"a\u0000":2,"ab":3}', Rax::CanonicalJSON.generate(h)
    end

    def test_property
      rng = Random.new(PROPERTY_SEED)
      1.upto(PROPERTY_COUNT) do |i|
        floats = []
        v = generate_value(rng, 0, floats)
        s = Rax::CanonicalJSON.generate(v)

        # Round trip: parsing the output with the standard JSON.parse and
        # regenerating gives the same bytes. An integral double below 1e21
        # comes back as an Integer and must print the same text by the
        # Integer rule.
        assert_equal s, Rax::CanonicalJSON.generate(JSON.parse(s)),
          -> { "round trip #{i} (seed #{PROPERTY_SEED}, value #{v.inspect})" }

        # Permutation: re-inserting every hash's keys in a shuffled order
        # gives the same output.
        assert_equal s, Rax::CanonicalJSON.generate(shuffled(v, rng)),
          -> { "permutation #{i} (seed #{PROPERTY_SEED}, value #{v.inspect})" }

        # No whitespace outside strings, and the output is valid JSON.
        assert_json_shape(s, i)

        # Each generated double survives the trip as the same double (or
        # both zero).
        floats.each do |x|
          f = Float(Rax::CanonicalJSON.generate(x))
          assert f == x || (f.zero? && x.zero?),
            -> { "double not preserved: #{x} -> #{f} (seed #{PROPERTY_SEED}, value #{v.inspect})" }
        end
      end
    end

    def test_rejected_inputs
      rejected = {
        "NaN" => Float::NAN,
        "+Infinity" => Float::INFINITY,
        "-Infinity" => -Float::INFINITY,
        "2**53 + 1" => 2**53 + 1,
        "-(2**53) - 1" => -(2**53) - 1,
        "1234567890123456789" => 1234567890123456789,
        "2**64 (exact)" => 2**64,
        "10**21" => 10**21,
        "10**400" => 10**400,
        "Symbol value" => :sym,
        "Symbol key" => { :k => 1 },
        "non-String (Integer) key" => { 1 => "a" },
        "non-String (Symbol) key" => { :k => "a" },
        "BINARY (invalid byte) string value" => "\xFF".b,
        "BINARY (invalid byte) string key" => { "\xFF".b => 1 },
        "UTF-8 tagged but invalid string value" => (+"\xFF").force_encoding(Encoding::UTF_8),
        "UTF-8 tagged but invalid string key" => { (+"\xFF").force_encoding(Encoding::UTF_8) => 1 },
        "UTF-16LE encoding string" => "x".encode(Encoding::UTF_16LE),
        "Rational" => Rational(1, 3),
        "BigDecimal" => BigDecimal("1.5"),
        "Time" => Time.at(0),
        "Regexp" => /./,
        "Proc" => -> {},
        "Object" => Object.new,
        "nested rejected value (Integer)" => { "a" => [1, 2**64] },
      }
      rejected.each do |label, value|
        assert_raises(Rax::CanonicalJSON::Error, "expected #{label} to be rejected") do
          Rax::CanonicalJSON.generate(value)
        end
      end

      # One nested case: the message names the path of the offender.
      e = assert_raises(Rax::CanonicalJSON::Error) do
        Rax::CanonicalJSON.generate({ "a" => [1, { "k" => Float::NAN }] })
      end
      assert_includes e.message, '$["a"][1]["k"]'
      assert_includes e.message, "NaN"

      # Integer cases from the spec: these qualify and print as themselves.
      assert_equal "100000000000000000000", Rax::CanonicalJSON.generate(100000000000000000000)
      assert_equal "18446744073709552000", Rax::CanonicalJSON.generate(18446744073709552000)
      assert_equal("[100000000000000000000,18446744073709552000]",
        Rax::CanonicalJSON.generate([100000000000000000000, 18446744073709552000]))
    end

    def test_duplicate_keys_in_identity_hash_are_rejected
      h = {}.compare_by_identity
      h[+"k"] = 1
      h[+"k"] = 2
      e = assert_raises(Rax::CanonicalJSON::Error) { Rax::CanonicalJSON.generate({ "outer" => h }) }
      assert_includes e.message, "$[\"outer\"]"
      assert_includes e.message, "duplicate"
      # distinct keys in an identity hash are fine
      ok = {}.compare_by_identity
      ok[+"b"] = 2
      ok[+"a"] = 1
      assert_equal '{"a":1,"b":2}', Rax::CanonicalJSON.generate(ok)
    end

    def test_error_messages_are_bounded
      big = ("\xFF".b * 5_000_000).force_encoding(Encoding::UTF_8)
      e = assert_raises(Rax::CanonicalJSON::Error) { Rax::CanonicalJSON.generate([big]) }
      assert_operator e.message.bytesize, :<=, Rax::CanonicalJSON::MAX_MESSAGE_BYTES
      assert_includes e.message, "5000000 bytes"
      huge_key = { ("k" * 5_000_000) => Float::NAN }
      e = assert_raises(Rax::CanonicalJSON::Error) { Rax::CanonicalJSON.generate(huge_key) }
      assert_operator e.message.bytesize, :<=, Rax::CanonicalJSON::MAX_MESSAGE_BYTES
      assert e.message.valid_encoding?
      e = assert_raises(Rax::CanonicalJSON::Error) { Rax::CanonicalJSON.generate([10**5000]) }
      assert_operator e.message.bytesize, :<=, Rax::CanonicalJSON::MAX_MESSAGE_BYTES
    end

    def test_rejection_never_runs_the_values_code
      hostile = Object.new
      def hostile.inspect = raise("inspect called")
      def hostile.to_s = raise("to_s called")
      def hostile.class = raise("class called")
      e = assert_raises(Rax::CanonicalJSON::Error) { Rax::CanonicalJSON.generate([hostile]) }
      assert_includes e.message, "Object"
      e = assert_raises(Rax::CanonicalJSON::Error) { Rax::CanonicalJSON.generate({ "b" => BasicObject.new }) }
      assert_includes e.message, "BasicObject"
      e = assert_raises(Rax::CanonicalJSON::Error) { Rax::CanonicalJSON.generate({ hostile => 1 }) }
      assert_includes e.message, "object key"
    end

    def test_frozen_utf8_and_input_unchanged
      input = { "b" => [1, 2.5], "a" => { "z" => nil, "y" => true }, "s" => "\u{1F600}" }
      copy = Marshal.load(Marshal.dump(input))
      out = Rax::CanonicalJSON.generate(input)
      assert_equal Encoding::UTF_8, out.encoding
      assert out.frozen?
      assert_equal copy, input, "the input hash was changed by generate"
    end

    private

    # No whitespace outside strings and a single valid JSON document.
    def assert_json_shape(s, i)
      in_string = false
      escaped = false
      s.each_char do |c|
        if in_string
          if escaped
            escaped = false
          elsif c == "\\"
            escaped = true
          elsif c == '"'
            in_string = false
          end
        else
          refute_includes " \t\n\r", c,
            -> { "whitespace outside strings in output #{i} (seed #{PROPERTY_SEED}): #{s.inspect}" }
        end
      end
      refute in_string, -> { "unterminated string in output #{i} (seed #{PROPERTY_SEED}): #{s.inspect}" }
      begin
        JSON.parse(s)
      rescue JSON::ParserError => e
        flunk "invalid JSON in output #{i} (seed #{PROPERTY_SEED}): #{e.message}"
      end
    end

    # Re-insert every hash's keys in a shuffled order.
    def shuffled(value, rng)
      case value
      when Hash then value.to_a.shuffle(random: rng).to_h
      when Array then value.map { |elem| shuffled(elem, rng) }
      else value
      end
    end

    # A random JSON-shaped value: nested Hash/Array (depth up to 6; at the
    # maximum depth a container slot becomes a leaf),
    # strings of ASCII, control, multibyte and astral characters,
    # integers within ±2**53, and finite doubles (which include integral
    # doubles with 2**53 < |x| < 1e21). Every Float produced is appended
    # to floats.
    def generate_value(rng, depth, floats)
      case depth >= 6 ? rng.rand(7) : rng.rand(12)
      when 0 then nil
      when 1 then rng.rand(2).zero?
      when 2, 3 then generate_string(rng)
      when 4
        rng.rand(2) == 0 ? rng.rand(-2**53..2**53) : 0
      when 5, 6
        x = nil
        until x&.finite?
          x = random_double(rng)
        end
        floats << x
        x
      when 7..11
        n = rng.rand(4)
        if rng.rand(2).zero?
          Array.new(n) { generate_value(rng, depth + 1, floats) }
        else
          Array.new(n) { [generate_key(rng), generate_value(rng, depth + 1, floats)] }.to_h
        end
      end
    end

    # A finite double: a random bit pattern, or -0.0, or an integral
    # double with 2**53 < |x| < 1e21, or the pattern scaled by a power of
    # ten (which may overflow to Infinity; the caller retries).
    def random_double(rng)
      bits = Array.new(8) { rng.rand(256) }.pack("C*")
      x = bits.unpack1("G")
      case rng.rand(4)
      when 0 then -0.0
      when 1 then (rng.rand((2**53 + 1)...10**21) * [1, -1].sample(random: rng)).to_f
      when 2 then x * 10**rng.rand(-18..18)
      else x
      end
    end

    def generate_key(rng)
      case rng.rand(2)
      when 0 then generate_string(rng)
      else 3.times.map { ("a".."z").to_a.sample(random: rng) }.join
      end
    end

    def generate_string(rng)
      len = rng.rand(10)
      chars = Array.new(len) do
        case rng.rand(8)
        when 0, 1 then "\u0000"
        when 2 then [rng.rand(32)].pack("U") # control character
        when 3 then ("a".."z").to_a.sample(random: rng)
        when 4 then "\u007F"
        when 5 then "\u2028"
        when 6 then "\u{FF61}"
        else [rng.rand(0x10000..0x10FFFF)].pack("U") # astral character
        end
      end
      chars.join
    end
  end
end
