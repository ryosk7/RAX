# frozen_string_literal: true

require "test_helper"
require "rax/script"

module Rax
  class ScriptTest < Minitest::Test
    def run_ok(source, locals = {}, **limits)
      outcome = Script.run(source, locals: locals, limits: Script::Limits.new(**limits))
      assert_equal :ok, outcome.status, outcome.error
      outcome.value
    end

    def run_error(source, status, locals = {}, **limits)
      outcome = Script.run(source, locals: locals, limits: Script::Limits.new(**limits))
      assert_equal status, outcome.status, outcome.error || outcome.value.inspect
      outcome.error
    end

    def test_values_operators_and_interpolation
      assert_equal 7, run_ok("1 + 2 * 3")
      assert_equal 2.5, run_ok("5 / 2.0")
      assert_equal [3, 1, -3], run_ok("[7 / 2, 7 % 2, -(3)]")
      assert_equal %(v={x: [1, 2, 3], "k" => 2.5} 3 1..2 ), run_ok('a = [1, 2]; a << 3; h = {x: a, "k" => 2.5}; "v=#{h} #{a.length} #{1..2} #{nil}"')
      assert_equal [true, false, true, false], run_ok("[1 == 1.0, 1 != 1, !nil, [1] == [2]]")
      assert_equal :sym, run_ok(":sym")
      assert_equal "AB", run_ok('"ab".upcase')
      assert_equal [nil, 2], run_ok("x = nil; [x&.length, [1, 2].last]")
    end

    def test_locals_persist_in_the_given_environment
      locals = {}
      run_ok("count = 1; list = [1]", locals)
      assert_equal 2, run_ok("count += 1; list << count; count", locals)
      assert_equal({ "count" => 2, "list" => [1, 2] }, locals)
    end

    def test_control_flow
      assert_equal 600, run_ok("i = 0; while i < 10; i += 1; next if i.odd?; break i * 100 if i > 5; end")
      assert_equal :mid, run_ok("case 5 when 1..3 then :low when 4..6 then :mid else :high end")
      assert_equal "b", run_ok('case "b" when "a" then "a" when "b", "c" then "b" end')
      assert_equal :pos, run_ok("x = 3; case when x < 0 then :neg else :pos end")
      assert_equal 2, run_ok("x = 1; begin; x = 2; end while x < 0; x")
      assert_equal 3, run_ok("x = 0; x += 1 until x == 3; x")
      assert_equal [2, 1], run_ok("a, b = 1, 2; a, b = b, a; [a, b]")
      assert_equal 5, run_ok("return 5; 6")
      assert_equal 1, run_ok("x = false; x || 1")
      assert_equal "small", run_ok('n = 1; unless n > 5 then "small" else "big" end')
      assert_equal({ c: 2 }, run_ok("h = {}; h[:c] ||= 0; h[:c] += 1; h[:c] += 1; h"))
      assert_equal 1, run_ok("x ||= 1; x &&= x; x")
    end

    def test_rescue_else_ensure
      assert_equal ["divided by 0", 3], run_ok("z = 0; m = begin; 1/0; rescue ZeroDivisionError => e; e.message; ensure; z = 3; end; [m, z]")
      assert_equal %w[body else ensure], run_ok('log = []; begin; log << "body"; rescue; log << "rescue"; else; log << "else"; ensure; log << "ensure"; end; log')
      assert_equal :r, run_ok('raise "q" rescue :r')
      assert_equal "KeyError", run_ok('begin; {}.fetch(:a); rescue IndexError => e; e.inspect; end').slice(2, 8)
      assert_equal "denied", run_ok('begin; raise Rax::Denied, "denied"; rescue Rax::Denied => e; e.message; end')
      assert_equal %w[ensure], run_ok('log = []; i = 0; while true; begin; break; ensure; log << "ensure"; end; end; log')
      assert_equal "second", run_ok('begin; raise TypeError, "t"; rescue ArgumentError; "first"; rescue TypeError, NameError; "second"; end')
    end

    def test_uncaught_and_reraised_errors
      assert_equal "snippet:1: bad (ArgumentError)\n  1 | raise ArgumentError, \"bad\"", run_error('raise ArgumentError, "bad"', :error)
      assert_includes run_error('begin; raise "x"; rescue => e; raise e; end', :error), "x (RuntimeError)"
      assert_includes run_error('begin; raise "x"; rescue TypeError; 1; end', :error), "(RuntimeError)"
      assert_includes run_error('raise [:class, "Foo"]', :error), "exception class/object expected (TypeError)"
    end

    # Golden error texts (design 5.5, acceptance 1).
    def test_golden_error_texts
      assert_equal <<~TEXT.chomp, run_error("list = [1]\nlst.size", :error)
        snippet:2: undefined local variable or method 'lst' for main (NameError)
          2 | lst.size
        Did you mean?  list
      TEXT
      assert_equal <<~TEXT.chomp, run_error("x = 1\nx.evn?", :error)
        snippet:2: undefined method 'evn?' for an instance of Integer (NoMethodError)
          2 | x.evn?
        Did you mean?  even?
      TEXT
      assert_equal <<~TEXT.chomp, run_error("x = \n", :syntax)
        snippet:1: syntax error (SyntaxError)
          1 | x = 
            |   ^ expected an expression after `=`
          (1 more syntax error(s) after this one)
      TEXT
      assert_equal <<~TEXT.chomp, run_error("items = [1]\nObjectSpace.each_object", :unsupported)
        snippet:2: `ObjectSpace` is not supported in RAX Script: constants are not available, except error classes in rescue and raise (Unsupported)
          2 | ObjectSpace.each_object
      TEXT
      assert_equal <<~TEXT.chomp, run_error("[1].fetch(1, 2, 3)", :error)
        snippet:1: wrong number of arguments (given 3, expected 1..2) (ArgumentError)
          1 | [1].fetch(1, 2, 3)
      TEXT
      assert_equal <<~TEXT.chomp, run_error("{a: 1}.fetch(:b)", :error)
        snippet:1: key not found: :b (KeyError)
          1 | {a: 1}.fetch(:b)
      TEXT
      assert_equal <<~TEXT.chomp, run_error("1 + \"a\"", :error)
        snippet:1: String can't be coerced into Integer (TypeError)
          1 | 1 + "a"
      TEXT
      assert_equal <<~TEXT.chomp, run_error("1.abs(2)", :error)
        snippet:1: wrong number of arguments (given 1, expected 0) (ArgumentError)
          1 | 1.abs(2)
      TEXT
      assert_equal <<~TEXT.chomp, run_error("@x = 1", :unsupported)
        snippet:1: `@x = 1` is not supported in RAX Script: instance variables are not supported; use a local variable (Unsupported)
          1 | @x = 1
      TEXT
      assert_equal <<~TEXT.chomp, run_error("rescue_me = 1\nbegin; 1; rescue Foo; 2; end", :unsupported)
        snippet:2: `Foo` is not an error class RAX Script knows (known: #{Script::ERROR_CLASSES.keys.join(", ")}) (Unsupported)
          2 | begin; 1; rescue Foo; 2; end
      TEXT
    end

    # Acceptance 3: an infinite loop stops at the step budget at the same
    # step on every run.
    def test_step_budget_is_deterministic
      outcomes = Array.new(3) { Script.run("x = 0\nwhile true\n  x += 1\nend", limits: Script::Limits.new(max_steps: 5000)) }
      assert_equal [:budget], outcomes.map(&:status).uniq
      assert_equal 1, outcomes.map(&:steps).uniq.length
      assert_equal 1, outcomes.map(&:error).uniq.length
      assert_includes outcomes[0].error, "step budget of 5000 exceeded (BudgetExceeded)"
      locals = {}
      Script.run("x = 0\nwhile true\n  x += 1\nend", locals: locals, limits: Script::Limits.new(max_steps: 5000))
      again = {}
      Script.run("x = 0\nwhile true\n  x += 1\nend", locals: again, limits: Script::Limits.new(max_steps: 5000))
      assert_equal locals, again
    end

    def test_budget_errors_cannot_be_rescued
      assert_includes run_error("begin; while true; end; rescue => e; 1; end", :budget, max_steps: 100), "step budget"
      assert_includes run_error("x = 1; ensured = 0; begin; while true; end; ensure; ensured = 1; end", :budget, max_steps: 100), "step budget"
    end

    def test_size_caps
      assert_includes run_error("x = 1; 20.times", :error), "times needs a block in RAX Script"
      assert_includes run_error("x = 2; i = 0; while i < 20; x = x * x; i += 1; end", :budget, max_int_bits: 256), "beyond the limit of 256"
      assert_includes run_error('s = "ab"; while true; s = s + s; end', :budget, max_string_bytes: 1000), "String of bytes"
      assert_includes run_error('s = "ab"; while true; s << s; end', :budget, max_string_bytes: 1000), "String of bytes"
      assert_includes run_error("a = []; while true; a << 1; end", :budget, max_collection_length: 50), "length of 51"
      assert_includes run_error("a = []; a[1000] = 1", :budget, max_collection_length: 50), "length of 1001"
      assert_includes run_error("(1..100).to_a", :budget, max_collection_length: 50), "length of 100"
      assert_includes run_error("(1..).to_a", :error), "endless or beginless range"
      assert_includes run_error("x = #{"9" * 3000}", :budget, max_int_bits: 8192), "Integer of bits"
      assert_includes run_error("x = 1\n#{"[" * 120}#{"]" * 120}", :budget), "nested deeper than 100"
      assert_includes run_error("x = 1\n" + ("x;" * 20_000), :budget, max_source_bytes: 32 * 1024), "the limit is 32768"
    end

    def test_deeply_nested_values_end_the_turn_instead_of_crashing
      locals = {}
      run_ok("a = []; b = []", locals)
      deep_a = locals["a"]
      deep_b = locals["b"]
      100_000.times do
        deep_a = [deep_a]
        deep_b = [deep_b]
      end
      locals["a"] = deep_a
      locals["b"] = deep_b
      assert_includes Fiber.new { run_error("a == b", :budget, locals) }.resume, "nested deeper than 100"
      assert_includes run_error("a == b", :budget, locals), "nested deeper than 100", "the same outside a Fiber"
      assert_includes run_error("a.inspect", :budget, locals), "nested deeper than"
    end

    # Hash keys are frozen, as in Ruby; snapshots record it (design 5.2).
    def test_hash_keys_are_frozen_as_in_ruby
      assert_includes run_error('h = {"a" => 1}; k = h.keys[0]; k << "b"', :error), "can't modify frozen String"
      assert_equal "a", run_ok('s = nil.to_s; s << "a"; s')
    end

    def test_hash_keys_must_be_scalars
      assert_includes run_error("{[1] => 2}", :error), "a Hash key must be"
      assert_includes run_error("h = {}; h[{}] = 1", :error), "a Hash key must be"
      assert_equal({ 1 => 2, nil => 3, 1.5 => 4, "s" => 5, s: 6, true => 7 }, run_ok('{1 => 2, nil => 3, 1.5 => 4, "s" => 5, s: 6, true => 7}'))
    end

    def test_invalid_utf8_literals_are_errors
      assert_includes run_error('"\xff"', :error), "(EncodingError)"
    end

    # Display must print what Ruby prints.
    def test_inspect_matches_ruby
      samples = [nil, true, 1, -2.5, 1e20, -0.0, Float::NAN, "a\"b\n\u00e9", :sym, :"a b", [], {},
                 [1, [2, "x"], { a: 1 }], { "k" => [1], 2 => nil, nil => :v, :"x-y" => 1, a?: 2, é: 3, "+": 4 },
                 (1..2), (1...), (..5), (nil..nil)]
      cyclic = [1]
      cyclic << cyclic
      cyclic_hash = {}
      cyclic_hash[:self] = cyclic_hash
      samples << cyclic << cyclic_hash
      samples.each do |value|
        assert_equal value.inspect, Script::Display.inspect(value, max_bytes: 10_000)
        expected = value.is_a?(Array) || value.is_a?(Hash) ? value.inspect : value.to_s
        assert_equal expected, Script::Display.to_s(value, max_bytes: 10_000)
      end
    end
  end
end
