# frozen_string_literal: true

require "test_helper"
require "rws/analysis"

module RWS
  class AnalysisTest < Minitest::Test
    def test_code_that_parses_has_no_syntax_error
      assert_nil Analysis.syntax_error("x = 1\nx + 1", [], "turn-0001.rb")
    end

    def test_a_syntax_error_names_the_line_and_carets_the_spot
      text = Analysis.syntax_error("x = 1\ny = (x +", [], "turn-0003.rb")
      assert_match(/\Aturn-0003\.rb:2: /, text)
      assert_includes text, "    y = (x +\n"
    end

    def test_the_session_locals_change_how_code_parses
      # With `foo` a local, `foo [1]` indexes it; without, it is a call with an array argument.
      assert_nil Analysis.syntax_error("foo [1]", [:foo], "t.rb")
      tree = Analysis.parse("foo [1]", [:foo]).value.statements.body.first
      assert_equal :[], tree.name
    end

    # As Ruby's own error_highlight does: the dot and the name.
    def test_the_caret_points_at_the_method_name
      code = "name = 'a'\ntotal = name.lenght"
      call = Analysis.parse(code, []).value.breadth_first_search { _1.is_a?(Ruby::Prism::CallNode) && _1.name == :lenght }
      assert_equal "    total = name.lenght\n                ^^^^^^^", Analysis.caret(code, [], call.node_id, "NoMethodError")
    end

    def test_an_unknown_node_gives_no_caret
      assert_nil Analysis.caret("x = 1", [], 99_999, "RuntimeError")
      assert_nil Analysis.caret("x = 1", [], nil, "RuntimeError")
      assert_nil Analysis.caret("x = 1", [], "3", "RuntimeError")
    end

    def names(code, *locals) = Analysis.names(code, locals).then { [_1.used.sort, _1.read.sort, _1.all] }

    def test_the_names_a_turn_uses
      assert_equal [%w[b rows], ["rows"], false], names("b = rows.size", "rows", "other")
      assert_equal [["rows"], [], false], names("rows = 1\nputs rows", "rows")
      assert_equal [["rows"], ["rows"], false], names("rows = rows.sort", "rows")
      assert_equal [["rows"], ["rows"], false], names("rows += [1]", "rows")
      assert_equal [%w[a rows], ["rows"], false], names("a, rows = rows", "a", "rows")
      assert_equal [%w[@log LIMIT], %w[@log LIMIT], false], names("@log.first(LIMIT)")
      assert_equal [%w[$n $recs], ["$recs"], false], names("$n = $recs.size")
    end

    def test_a_block_or_a_method_may_have_a_local_of_the_same_name
      assert_equal [["rows"], ["rows"], false], names("rows.each { |r| r }", "rows", "r")
      assert_equal [["rows"], ["rows"], false], names("3.times { -> { rows } }", "rows")
      assert_equal [[], [], false], names("def m(rows) = rows", "rows")
      ["def rows.first = 1", "class << rows; end", "class A < rows; end"].each do |code|
        assert_includes names(code, "rows")[1], "rows", code
      end
    end

    def test_code_that_may_use_any_name
      ["eval('ro' + 'ws')", "binding", "local_variable_get(x)", "send(:eval, 'rows')", "send(name)", "load 'a.rb'", "TOPLEVEL_BINDING"].each do |code|
        assert names(code, "rows").last, code
      end
      ["Marshal.load(s)", "o.send(:size)", "rows.map(&:first)"].each { |code| refute names(code, "rows").last, code }
    end
  end
end
