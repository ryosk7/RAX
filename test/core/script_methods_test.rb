# frozen_string_literal: true

require "test_helper"
require "rax/script"
require "rax/value"

module Rax
  # core/S5: the method tables, iterators, regexps, format and the budgets.
  class ScriptMethodsTest < Minitest::Test
    def outcome(source, locals = {}, **limits)
      Script.run(source, locals: locals, limits: Script::Limits.new(**limits))
    end

    def run_ok(source, locals = {}, **limits)
      result = outcome(source, locals, **limits)
      assert_equal :ok, result.status, result.error
      result.value
    end

    def run_error(source, status, **limits)
      result = outcome(source, **limits)
      assert_equal status, result.status, result.error || result.value.inspect
      result.error
    end

    # Acceptance 1: results of allowed methods equal Ruby's. Every entry of
    # the tables that takes no block is called on sample receivers with
    # arguments drawn from a pool; Ruby runs the same expression (test code,
    # evaluated by the test only) and the value or the error class must
    # agree. Documented deviations are listed.
    RECEIVERS = {
      Integer => ["7", "-3", "0", "2 ** 70"], Float => ["2.5", "-0.5", "1e20"],
      String => ['"Hello, World"', '"a,b,,c"', '""', '"ß straße"'], Symbol => [":abc"],
      Array => ["[3, 1, 2]", '["b", "a", "b"]', "[[1, 2], [3, 4]]", "[]", "[1, nil, 2.5]"],
      Hash => ['{a: 1, b: 2}', '{"x" => [1], 2 => nil}', "{}"], Range => ["(1..4)", "(1...10)", "(3..1)"],
    }.freeze
    ARGUMENTS = ["0", "2", "-1", "1.5", '"a"', '","', ":a", "[1]", "nil", "(0..1)", '{a: 3}'].freeze
    # Deviations of design 5.4: match returns a Hash; customs are checked by
    # their own tests.
    SKIP = %w[match % * join flatten inject reduce sum count dup].freeze

    def test_methods_agree_with_ruby
      checked = 0
      mismatches = []
      Script::Methods::TABLES.each do |klass, table|
        (RECEIVERS[klass] || []).each do |receiver|
          table.each do |name, entry|
            next if entry.block == :required || SKIP.include?(name) || !name.match?(/\A[a-z_]/)

            entry.arity.to_a.select { |n| n <= 2 }.first(3).each do |n|
              ARGUMENTS.repeated_permutation(n).first(n.zero? ? 1 : 25).each do |args|
                mismatch = compare("(#{receiver}).#{name}(#{args.join(", ")})", entry)
                mismatches << mismatch if mismatch
                checked += 1
              end
            end
          end
        end
      end
      assert_operator checked, :>, 2000
      assert_empty mismatches.first(30), "#{mismatches.length} mismatches"
    end

    BLOCKS = ["{ |x| x }", "{ |a, b| b }", "{ |x| x.nil? }", "{ |x, i| [i, x] }"].freeze

    def test_iterators_agree_with_ruby
      checked = 0
      mismatches = []
      Script::Methods::TABLES.each do |klass, table|
        # The oracle would run (2 ** 70).times for ever; RAX stops it at the
        # step budget (tested elsewhere).
        (RECEIVERS[klass] || []).reject { |r| r == "2 ** 70" }.each do |receiver|
          table.each do |name, entry|
            next if entry.block == :none || SKIP.include?(name) || !name.match?(/\A[a-z_]/)

            args_list = entry.arity.min.zero? ? [[]] : [["2"], ["[]"]].select { |a| a.length >= entry.arity.min }
            args_list.each do |args|
              BLOCKS.each do |block|
                arguments = args.empty? ? "" : "(#{args.join(", ")})"
                mismatch = compare("(#{receiver}).#{name}#{arguments} #{block}", entry)
                mismatches << mismatch if mismatch
                checked += 1
              end
            end
          end
        end
      end
      assert_operator checked, :>, 500
      assert_empty mismatches.first(30), "#{mismatches.length} mismatches"
    end

    # nil when RAX agrees with Ruby; otherwise a description. When Ruby's
    # result is not a RAX value (a Rational, an Enumerator), RAX must refuse.
    def compare(source, entry)
      expected = begin
        # Test-only oracle: plain Ruby on the same expression, with mutable
        # String literals as in RAX Script.
        value = Kernel.eval("# frozen_string_literal: false\n#{source}")
        value = value.to_a if entry.block == :enum && value.is_a?(Enumerator)
        [:ok, value]
      rescue StandardError => e
        [:error, e.class]
      end
      result = Script.run(source)
      return if result.status == :budget # a cap may refuse what Ruby computes

      if expected[0] == :error || !representable?(expected[1])
        return if result.status != :ok

        return "#{source}: Ruby gave #{expected.inspect}; RAX gave #{result.value.inspect}"
      end
      # Deviation: counts, widths and indexes must be Integers in RAX Script
      # (Ruby also takes a Float through to_int, and ignores the argument of
      # last on an empty Range).
      return if result.status == :error && result.error.include?("must be an Integer")
      return "#{source}: Ruby gave #{expected[1].inspect}; RAX: #{result.error}" unless result.status == :ok
      return if expected[1].is_a?(Float) && expected[1].nan? && result.value.is_a?(Float) && result.value.nan?
      return if expected[1].eql?(result.value) || (expected[1] == result.value && expected[1].class == result.value.class)

      "#{source}: Ruby gave #{expected[1].inspect}; RAX gave #{result.value.inspect}"
    end

    def representable?(value)
      Value.value?(value)
    end

    def test_iterators_and_blocks
      assert_equal [2, 4, 6], run_ok("[1, 2, 3].map { |x| x * 2 }")
      assert_equal %w[A B], run_ok('["a", "b"].map(&:upcase)')
      assert_equal [[:a, 2], [:b, 4]], run_ok("{a: 1, b: 2}.map { |k, v| [k, v * 2] }")
      assert_equal({ b: 4 }, run_ok("{a: 1, b: 2}.select { |k, v| v > 1 }.transform_values { |v| v * 2 }"))
      assert_equal [[1, 0], [2, 1]], run_ok("[1, 2].each_with_index.map { |x, i| [x, i] }")
      assert_equal [[1, 2], [3]], run_ok("[1, 2, 3].each_slice(2).to_a")
      assert_equal 6, run_ok("[1, 2, 3].inject(:+)")
      assert_equal 16, run_ok("[1, 2, 3].reduce(10) { |memo, x| memo + x }")
      assert_equal 1.0, run_ok("([0.1] * 10).sum")
      assert_equal "abc", run_ok('["a", "b", "c"].sum("")')
      assert_equal 10, run_ok("(1..4).sum")
      assert_equal 2, run_ok("[1, 2, 3].count(&:odd?)")
      assert_equal "1-2-3", run_ok("[1, [2, [3]]].join(\"-\")")
      assert_equal [1, 2, 3], run_ok("[1, [2, [3]]].flatten")
      assert_equal({ odd: [1, 3], even: [2] }, run_ok("[1, 2, 3].group_by { |x| x.odd? ? :odd : :even }"))
      assert_equal 3, run_ok("[1, 2, 3, 4].find { |x| x > 2 }")
      assert_equal 30, run_ok("[1, 2, 3].each { |x| break x * 10 if x == 3 }")
      assert_equal [1, nil, 3], run_ok("[1, 2, 3].map { |x| next if x == 2; x }")
      assert_equal [[1, 2], 3], run_ok("[[[1, 2], 3]].map { |(a, b), c| [[a, b], c] }.first")
      assert_equal 3, run_ok("total = 0; 3.times { |i| total += 1 }; total")
      assert_equal "outer", run_ok('x = "outer"; [1].each { |x| x }; x')
      assert_equal [1, 3], run_ok("[1, 2, 3].reject(&:even?)")
      assert_equal [3, 2, 1], run_ok("[1, 2, 3].sort { |a, b| b <=> a }")
      assert_equal [6, 3], run_ok("[[1, 2, 3], [3]].map { |xs| xs.sum }")
      assert_equal({ "a" => 2, "b" => 1 }, run_ok('["a", "b", "a"].tally'))
    end

    def test_block_locals_do_not_leak
      locals = {}
      run_ok("[1, 2].each { |item| tmp = item }", locals)
      refute locals.key?("item")
      refute locals.key?("tmp")
    end

    def test_regexps
      assert_equal true, run_ok('"a1b22".match?(/\d+/)')
      assert_equal %w[1 22], run_ok('"a1b22".scan(/\d+/)')
      assert_equal "a-b--", run_ok('"a1b22".gsub(/\d/, "-")')
      assert_equal "a<1>b<2><2>", run_ok('"a1b22".gsub(/\d/) { |d| "<#{d}>" }')
      assert_equal({ 0 => "2026-12", 1 => "2026", 2 => "12", y: "2026", m: "12" },
                   run_ok('"2026-12".match(/(?<y>\d+)-(?<m>\d+)/)'))
      assert_equal :word, run_ok('case "abc" when /\A\d+\z/ then :num when /\A\w+\z/ then :word end')
      assert_equal %w[a b c], run_ok('"a, b,c".split(/,\s*/)')
      assert_includes run_error('/(a)\1/.match?("aa")', :unsupported), "linear time"
      assert_includes run_error("/[/", :syntax), "invalid regular expression"
    end

    def test_format
      assert_equal "ab   |003.1|ff", run_ok('format("%-5s|%05.1f|%x", "ab", 3.14159, 255)')
      assert_equal "[1, \"a\"] 3", run_ok('"%s %d" % [[1, "a"], 3]')
      assert_equal "50%", run_ok('format("%d%%", 50)')
      assert_includes run_error('format("%p", 1)', :error), "unsupported format directive %p"
      assert_includes run_error('format("%d", "1")', :error), "takes an Integer or a Float"
      assert_includes run_error('format("%9999999999d", 1)', :budget), "format width"
    end

    def test_conversions
      assert_equal [12, 255, 2.5], run_ok('[Integer("12"), Integer("ff", 16), Float("2.5")]')
      assert_includes run_error('Integer("x")', :error), "(ArgumentError)"
    end

    # Review findings (S3/S4): each was a blocking escape from a budget or
    # from the Outcome.
    def test_bounds_that_raise_fail_closed
      assert_includes run_error("(..5).to_a", :error), "(RangeError)"
      assert_includes run_error("(..5).each_slice(2)", :error), "can't iterate from NilClass (TypeError)"
    end

    def test_hash_lookups_with_huge_keys_do_not_build_huge_messages
      source = 's = "x"; i = 0; while i < 14; s << s; i += 1; end; a = [s]; i = 0; while i < 14; a = a + a; i += 1; end; {}.fetch(a)'
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      error = run_error(source, :error)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1.0
      assert_operator error.bytesize, :<, 1000
      assert_includes error, "key not found"
      assert_equal [nil, false, :d], run_ok("a = [1]; h = {}; [h[a], h.key?(a), h.fetch(a, :d)]")
    end

    def test_shared_nesting_cannot_make_comparison_exponential
      source = "a = [1]; b = [1]; i = 0; while i < 40; a = [a, a]; b = [b, b]; i += 1; end; a == b"
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_includes run_error(source, :budget), "more than 1000000 elements"
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2.0
      assert_includes run_error(source.sub("a == b", "[a].include?(b)"), :budget), "elements"
      assert_includes run_error(source.sub("a == b", "[a, b].uniq"), :budget), "elements"
    end

    def test_long_names_skip_suggestions
      name = "x" * 10_000
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      locals = { "#{name}y" => 1 }
      error = Script.run(name, locals: locals).error
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.5
      refute_includes error, "Did you mean"
    end

    def test_rescue_takes_only_constants
      assert_includes run_error("x = 1; begin; raise 'a'; rescue x; end", :unsupported), "error class names"
    end

    def test_error_values_do_not_leak_class_names
      error = run_error('begin; raise "a"; rescue => e; 1 + e; end', :error)
      refute_includes error, "Rax::Script"
    end

    # Acceptance 3: worst cases stop at their cap.
    def test_budgets_stop_worst_cases
      assert_includes run_error('s = "x" * 1000; a = []; while true; a << s * 1000; end', :budget, max_alloc_bytes: 10_000_000), "allocated bytes"
      assert_includes run_error('"ab" * (2 ** 40)', :budget), "String of bytes"
      assert_includes run_error("[1] * (2 ** 40)", :budget), "Array of length"
      assert_includes run_error("[1, 2] .product([1] * 1000, [1] * 1000)", :budget), "Array of length"
      assert_includes run_error('s = "a" * 2000; s.gsub(/a/, s)', :budget), "String of bytes"
      assert_includes run_error("2 ** (2 ** 20)", :budget), "Integer result of bits"
      assert_includes run_error("1 << (2 ** 20)", :budget), "Integer result of bits"
      assert_includes run_error("a = [1] * 1000; b = [a] * 1000; b.flatten", :budget), "more than 1000000 elements"
      assert_includes run_error('"x".center(2 ** 30)', :budget), "String of bytes"
      assert_includes run_error("(1..).each { |x| x }", :budget, max_steps: 10_000), "step budget"
      assert_includes run_error("(1..).map { |x| x }", :budget, max_steps: 10_000), "step budget"
      assert_includes run_error("(1..10 ** 9).count(&:even?)", :budget, max_steps: 10_000), "step budget"
      assert_equal 1_000_000_000, run_ok("(1..10 ** 9).count")
      assert_equal 50_000, run_ok("a = []; i = 0; while i < 50_000; a << i; i += 1; end; a.length"), "appending is not quadratic"
      assert_includes run_error("a = [1]; i = 0; while i < 200; a = [a]; i += 1; end; a.flatten", :budget), "nested deeper"
      assert_includes run_error("x = 0; while true; x += 1; end", :budget, max_wall_ms: 50, max_steps: 10**12), "wall time"
    end
  end
end
