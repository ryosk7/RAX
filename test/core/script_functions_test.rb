# frozen_string_literal: true

require "test_helper"
require "rax/script"

module Rax
  # core/S7: def functions (design 5.3).
  class ScriptFunctionsTest < Minitest::Test
    def run_script(source, locals: {}, functions: {}, **limits)
      Script.run(source, locals: locals, functions: functions, limits: Script::Limits.new(**limits))
    end

    def ok(source, **options)
      outcome = run_script(source, **options)
      assert_equal :ok, outcome.status, outcome.error
      outcome.value
    end

    def error(source, **options)
      outcome = run_script(source, **options)
      refute_equal :ok, outcome.status, "expected an error from #{source}"
      outcome.error
    end

    def test_def_defines_a_function
      assert_equal :double, ok("def double(x) = x * 2")
      assert_equal 14, ok("def double(x)\n  x * 2\nend\ndouble(7)")
      assert_equal [3, 5], ok("def add(a, b = 1) = a + b; [add(2), add(2, 3)]")
      assert_equal "x-y", ok('def j(a, sep: "-", b:) = "#{a}#{sep}#{b}"; j("x", b: "y")')
      assert_equal "x+y", ok('def j(a, sep: "-", b:) = "#{a}#{sep}#{b}"; j("x", sep: "+", b: "y")')
      assert_equal true, ok("def even?(n) = n % 2 == 0; even?(4)")
      assert_equal 1, ok("def one = 1; one")
    end

    def test_functions_have_their_own_scope
      assert_includes error("x = 1; def f = x; f"), "undefined local variable or method 'x'"
      assert_equal 1, ok("x = 1; def f; x = 2; x; end; f; x")
      assert_equal 7, ok("def f(a); [1, 2].each { |i| a += i }; a; end; f(4)")
    end

    def test_return_and_recursion
      assert_equal 120, ok("def fact(n) = n <= 1 ? 1 : n * fact(n - 1); fact(5)")
      assert_equal :small, ok("def size(n); return :small if n < 10; :big; end; size(3)")
      assert_equal 3, ok("def first_big(a); a.each { |x| return x if x > 2 }; nil; end; first_big([1, 3, 5])")
    end

    def test_functions_persist_in_the_environment
      functions = {}
      ok("def greet(name) = \"hi \#{name}\"", functions: functions)
      assert_equal ["greet"], functions.keys
      assert_equal "greet(name)", functions["greet"].signature
      assert_equal "#<Func greet(name)>", functions["greet"].inspect
      assert_equal "hi bo", ok('greet("bo")', functions: functions)
      ok("def greet(name) = name.upcase", functions: functions)
      assert_equal "BO", ok('greet("bo")', functions: functions)
    end

    def test_argument_errors
      assert_includes error("def f(a) = a; f"), "wrong number of arguments to f (given 0, expected 1)"
      assert_includes error("def f(a, b = 1) = a; f(1, 2, 3)"), "(given 3, expected 1..2)"
      assert_includes error("def f(a:) = a; f"), "missing keyword: :a for f"
      assert_includes error("def f(a:) = a; f(a: 1, b: 2)"), "unknown keyword: :b for f"
      assert_equal({ a: 1 }, ok("def f(h) = h; f(a: 1)"))
      assert_includes error("def f = 1; f(1)"), "given 1, expected 0"
      assert_includes error("def puts(x) = x"), "built-in name"
      assert_includes error("def gret = 1; gre"), "Did you mean?  gret"
    end

    def test_break_outside_a_loop_in_a_function
      outcome = run_script("def f; [1].each { |x| break 5 }; end; f")
      assert_equal 5, outcome.value
    end

    def test_too_many_functions
      source = (1..4).map { |i| "def f#{i} = #{i}" }.join("; ")
      assert_includes error(source, max_functions: 3), "more than 3 functions"
      functions = {}
      ok("def f1 = 1; def f2 = 2", functions: functions)
      assert_equal 3, ok("def f1 = 3; f1", functions: functions, max_functions: 2)
    end

    # Two elements, since Ruby skips the block of uniq, sort_by and others
    # for one.
    SAMPLES = { Array => "[n, n]", Hash => "{ n => n, -n => n }", Range => "(1..2)", Integer => "2",
                String => '"aa"' }.freeze
    ARGUMENTS = [[], ["1"], ["0"], ["[]"], ["/a/"], ['"a"']].freeze

    def argument_text(args)
      args.empty? ? "" : "(#{args.join(", ")})"
    end

    # Recursion is bounded by max_eval_depth, never by the Ruby stack: in a
    # Fiber (as in a task, whose stack is smaller) and on the main stack the
    # result is the same, through every method that takes a block.
    def test_recursion_depth_is_deterministic
      sources = [
        "def f(n) = n == 0 ? 0 : 1 + f(n - 1); f(N)",
        "def f(n) = n == 0 ? 0 : [[n]].flat_map { |(x)| [1].map { f(x - 1) } }.first; f(N)",
      ]
      Script::Methods::TABLES.each do |klass, table|
        sample = SAMPLES[klass] or next
        table.each do |name, entry|
          next if entry.block == :none || !name.match?(/\A[a-z_]/)

          arguments = ARGUMENTS.find do |args|
            # Arguments with which the method calls its block.
            probe = "n = 1; #{sample}.#{name}#{argument_text(args)} { |x, y| raise \"called\" }"
            run_script(probe).error.to_s.lines.first.to_s.include?(": called (RuntimeError)")
          end
          next unless arguments

          sources << "def f(n); return 0 if n == 0; #{sample}.#{name}#{argument_text(arguments)} " \
                     "{ |x, y| f(n - 1) }; 0; end; f(N)"
        end
      end
      assert_operator sources.length, :>, 40
      sources.each do |template|
        source = template.sub("N", "100_000")
        main = run_script(source)
        fiber = Fiber.new { run_script(source) }.resume
        assert_equal :budget, main.status, source
        assert_equal main.error, fiber.error, source
        assert_includes main.error, "evaluation nested deeper than 128", source
      end
    end

    def test_a_redefined_function_is_parsed_again
      functions = {}
      ok('def f(s) = s.match?(/a/)', functions: functions)
      assert_equal true, ok('f("a")', functions: functions)
      ok('def f(s) = s.match?(/b/)', functions: functions)
      assert_equal false, ok('f("a")', functions: functions)
    end
  end
end
