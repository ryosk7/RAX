# frozen_string_literal: true

require "test_helper"
require "rax/script"

module Rax
  # core/S7 acceptance 1: snapshots round-trip every environment the
  # generator makes (aliasing, cycles, every tagged type).
  class SnapshotTest < Minitest::Test
    Snapshot = Script::Snapshot
    LIMITS = Script::Limits.new

    # A random environment: scalars of every kind, Strings frozen and not,
    # containers shared between places, cycles and frozen containers.
    class Generator
      def initialize(seed)
        @rng = Random.new(seed)
        @pool = []
      end

      def environment
        locals = {}
        @rng.rand(1..5).times { |i| locals["v#{i}"] = value(0) }
        containers = @pool.grep(Array) + @pool.grep(Hash)
        @rng.rand(0..3).times do
          break if containers.empty?

          target = containers.sample(random: @rng)
          inner = @pool.sample(random: @rng)
          next if target.frozen?

          target.is_a?(Array) ? target << inner : target[key] = inner
        end
        containers.each { |c| c.freeze if @rng.rand(12).zero? }
        locals
      end

      def value(depth)
        roll = @rng.rand(10)
        return @pool.sample(random: @rng) if roll < 2 && !@pool.empty?
        return scalar if depth > 3 || roll < 5

        container = roll < 8 ? [] : {}
        @pool << container
        @rng.rand(0..4).times { container.is_a?(Array) ? container << value(depth + 1) : container[key] = value(depth + 1) }
        container
      end

      def scalar
        case @rng.rand(14)
        when 0 then nil
        when 1 then true
        when 2 then false
        when 3 then @rng.rand(-1000..1000)
        when 4 then @rng.rand(2**53..2**80) * [1, -1].sample(random: @rng)
        when 5 then [0.0, -0.0, Float::NAN, Float::INFINITY, -Float::INFINITY, 1.5, 1e300, 2.0**60].sample(random: @rng)
        when 6 then %i[a b sym with_underscore ünï].sample(random: @rng)
        when 7 then (string = +"s#{@rng.rand(100)}é😀").tap { @pool << string }
        when 8 then -"frozen#{@rng.rand(5)}"
        when 9 then Range.new([nil, -3, 0].sample(random: @rng), [nil, 5, 2**70].sample(random: @rng), @rng.rand(2).zero?)
        when 10 then [/a+b/i, /x.y/m, /é/x].sample(random: @rng)
        when 11 then Script::Cap.new(name: "notes", target: "tool:notes")
        when 12 then Script::ErrorValue.new(class_name: "KeyError", message: "key not found: :x")
        else ""
        end
      end

      def key
        case @rng.rand(7)
        when 0 then nil
        when 1 then @rng.rand(10)
        when 2 then [0.5, -0.0, Float::NAN].sample(random: @rng)
        when 3 then "k#{@rng.rand(10)}"
        when 4 then %i[a b c].sample(random: @rng)
        when 5 then @rng.rand(2).zero?
        else 2**64 + @rng.rand(3)
        end
      end
    end

    FUNCTIONS = {
      "double" => Script::Func.new(name: "double", signature: "double(x)", source: "def double(x) = x * 2"),
    }.freeze

    def inspect_env(locals)
      Script::Display.inspect(locals, max_bytes: 1_000_000, max_depth: 1000)
    end

    def test_round_trip_property
      10_000.times do |seed|
        locals = Generator.new(seed).environment
        text = Snapshot.encode(locals: locals, functions: seed.even? ? FUNCTIONS : {})
        state = Snapshot.decode(text, limits: LIMITS)
        assert_equal text, Snapshot.encode(locals: state.locals, functions: state.functions), "seed #{seed}"
        assert_equal inspect_env(locals), inspect_env(state.locals), "seed #{seed}"
      end
    end

    def test_a_restored_environment_behaves_as_the_live_one
      locals = {}
      functions = {}
      source = 'a = [1]; b = [a, a]; a << b; s = "x"; t = [s, s]; h = {"k" => -0.0, big: 2 ** 80}; ' \
               'k = h.keys[0]; def twice(x) = [x, x]; r = /a+/; e = (raise KeyError, "no" rescue $!)'
      source = source.sub("(raise KeyError, \"no\" rescue $!)", "begin; raise KeyError, \"no\"; rescue => err; err; end")
      assert_equal :ok, Script.run(source, locals: locals, functions: functions).status
      text = Snapshot.encode(locals: locals, functions: functions)
      state = Snapshot.decode(text, limits: LIMITS)
      probe = 'a << 2; s << "y"; [b[0].length, b[1].length, t, h[:big] + 1, h["k"].to_s, twice(1), "aab".scan(r), ' \
              'e.message, (k << "x" rescue "frozen")]'
      expected = Script.run(probe, locals: locals, functions: functions).value
      actual = Script.run(probe, locals: state.locals, functions: state.functions).value
      assert_equal expected, actual
      assert_equal [3, 3, %w[xy xy], 2**80 + 1, "-0.0", [1, 1], ["aa"], "no", "frozen"], actual
    end

    def test_snapshots_refuse_what_is_not_canonical
      good = Snapshot.encode(locals: { "a" => [1, +"x"] })
      bad = [
        good.sub('{"$ref":0}', '{"$ref":5}'),
        good.sub('"format":"rax-snapshot/1"', '"format":"rax-snapshot/2"'),
        good.sub('"locals"', ' "locals"'),
        good.sub("[1,", "[1.0,"),
        good.sub('{"$ref":1}', '{"$eval":"1"}'),
        '{"format":"rax-snapshot/1","functions":[],"locals":[["r",{"$re":["(a)\\\\1",0]}]],"objects":[]}',
        '{"format":"rax-snapshot/1","functions":[],"locals":[["r",{"$re":["a",64]}]],"objects":[]}',
        '{"format":"rax-snapshot/1","functions":[],"locals":[["h",{"$ref":0}]],"objects":[{"h":[[{"$ref":1},1]]},{"a":[]}]}',
        '{"format":"rax-snapshot/1","functions":[],"locals":[["h",{"$ref":0}]],"objects":[{"h":[[{"$ref":1},1]]},{"s":"k"}]}',
        '{"format":"rax-snapshot/1","functions":[],"locals":[["a",{"$ref":0}]],"objects":[{"a":[]},{"a":[]}]}',
        '{"format":"rax-snapshot/1","functions":[],"locals":[["a",9007199254740993]],"objects":[]}',
        '{"format":"rax-snapshot/1","functions":[],"locals":[["a",{"$i":"12"}]],"objects":[]}',
        '{"format":"rax-snapshot/1","functions":[],"locals":[["a",1],["a",2]],"objects":[]}',
        '{"format":"rax-snapshot/1","functions":[],"locals":[["a",[[[[[[[[[[[[[1]]]]]]]]]]]]]],"objects":[]}',
        '{"format":"rax-snapshot/1","functions":[["f","f","x"],["f","f","x"]],"locals":[],"objects":[]}',
        "not json",
      ]
      bad.each do |text|
        assert_raises(Snapshot::Error, text) { Snapshot.decode(text, limits: LIMITS) }
      end
      assert_raises(Snapshot::Error) { Snapshot.decode(good, limits: LIMITS, max_bytes: 10) }
    end

    def test_encode_refuses_what_is_not_a_value
      [Object.new, Class.new(Array).new, Hash.new(1), "\xff".b, 1r, (1.0..2.0), [Object.new]].each do |value|
        assert_raises(Snapshot::Error, value.class.to_s) { Snapshot.encode(locals: { "x" => value }) }
      end
      assert_raises(Snapshot::Error) { Snapshot.encode(locals: { "x" => Array.new(10, 1) }, max_nodes: 5) }
      assert_raises(Snapshot::Error) { Snapshot.encode(locals: { "x" => "x" * 100 }, max_bytes: 50) }
    end

    def test_a_tampered_function_fails_when_called
      functions = { "f" => Script::Func.new(name: "f", signature: "f", source: "def f = eval('1')") }
      text = Snapshot.encode(locals: {}, functions: functions)
      state = Snapshot.decode(text, limits: LIMITS)
      outcome = Script.run("f", functions: state.functions)
      assert_equal :error, outcome.status
      functions = { "f" => Script::Func.new(name: "f", signature: "f", source: "def g = 1") }
      outcome = Script.run("f", functions: Snapshot.decode(Snapshot.encode(locals: {}, functions: functions),
                                                            limits: LIMITS).functions)
      assert_equal :internal, outcome.status
      functions = { "f" => Script::Func.new(name: "f", signature: "f", source: "class X; end") }
      outcome = Script.run("f", functions: functions)
      assert_equal :unsupported, outcome.status
    end

    def test_deep_values_do_not_overflow_the_stack
      deep = []
      cursor = deep
      100_000.times { cursor << (cursor = []) }
      text = Fiber.new { Snapshot.encode(locals: { "d" => deep }) }.resume
      state = Fiber.new { Snapshot.decode(text, limits: LIMITS) }.resume
      depth = 0
      cursor = state.locals["d"]
      (depth += 1; cursor = cursor[0]) until cursor.empty?
      assert_equal 100_000, depth
    end
  end
end
