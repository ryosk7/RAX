# frozen_string_literal: true

require "test_helper"
require "rax/value"

module Rax
  class ValueTest < Minitest::Test
    def round_trip(value)
      Value.decode(JSON.parse(Value.canonical(value)))
    end

    def test_numbers_keep_their_class_and_sign
      assert_equal [1, 1.0], round_trip([1, 1.0])
      assert_kind_of Float, round_trip(1.0)
      assert_equal "-0.0", round_trip(-0.0).to_s
      assert_equal [2**60, -(2**60), 2**53], round_trip([2**60, -(2**60), 2**53])
      assert round_trip(Float::NAN).nan?
      assert_equal [Float::INFINITY, -Float::INFINITY, 1e20, 1.0e-5, 0.1], round_trip([Float::INFINITY, -Float::INFINITY, 1e20, 1.0e-5, 0.1])
    end

    def test_equal_looking_values_encode_differently
      variants = [1, 1.0, "1", :"1", [1], { 1 => 1 }, { "1" => 1 }, { :"1" => 1 }, 1..1, nil, "$f"]
      canon = variants.map { |v| Value.canonical(v) }
      assert_equal canon.uniq, canon
    end

    def test_collections_ranges_and_symbols_round_trip
      value = { name: "a", "list" => [1, [2, nil], true], 3 => (1...4), nil => (..5), 2.5 => :sym, false => "x" }
      assert_equal value, round_trip(value)
      assert_equal value.keys, round_trip(value).keys, "insertion order is kept"
    end

    def test_decoded_values_are_fresh_and_unfrozen
      decoded = round_trip(["s", { "k" => [1] }])
      refute decoded.frozen?
      refute decoded[0].frozen?
      refute decoded[1]["k"].frozen?
    end

    def test_non_rax_values_are_rejected
      [Object.new, Time.now, Struct.new(:a).new(1), "\xff".b, "\xff".dup.force_encoding("UTF-8"), [1, Object.new],
       { [1] => 2 }, { { a: 1 } => 2 }, 1.0..2.0, Hash.new(0), Hash.new { 1 }, {}.compare_by_identity,
       Class.new(Array).new, Class.new(String).new("x").then { |s| [s] }, Class.new(Range).new(1, 2),
       { Class.new(String).new("k") => 1 }].each do |value|
        assert_raises(Value::Error, value.class.name.to_s) { Value.encode(value) }
      end
    end

    def test_cycles_and_depth_are_rejected
      cyclic = [1]
      cyclic << cyclic
      assert_raises(Value::Error) { Value.encode(cyclic) }
      deep = 70.times.reduce([]) { |acc, _| [acc] }
      assert_raises(Value::Error) { Value.encode(deep) }
      Value.encode(deep, max_depth: 100)
      shared = [1]
      Value.encode([shared, shared]) # shared, not cyclic
    end

    def test_shared_values_cannot_expand_without_bound
      dag = 60.times.reduce([]) { |acc, _| [acc, acc] }
      error = assert_raises(Value::Error) { Value.encode(dag, max_depth: 100) }
      assert_includes error.message, "more than"
    end

    def test_errors_name_the_position_not_the_content
      error = assert_raises(Value::Error) { Value.encode({ "secret" => [Object.new] }) }
      refute_includes error.message, "secret"
      assert_includes error.message, "Object"
    end

    def test_malformed_encodings_are_rejected
      ['{"$x":1}', '{"$i":"12"}', '{"$i":"0012345678901234567890"}', '{"$f":"1"}', '{"$f":"1.00"}', '{"$h":[[1]]}',
       '{"$h":[[[1],2]]}', '{"$h":[[1,1],[1,2]]}', '{"$r":[1.5,2,false]}', '{"$s":1}', '{"$f":"1.0","$s":"a"}',
       "9007199254740993"].each do |text|
        assert_raises(Value::Error, text) { Value.decode(JSON.parse(text)) }
      end
    end
  end
end
