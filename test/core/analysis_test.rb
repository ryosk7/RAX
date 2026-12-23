# frozen_string_literal: true

require "test_helper"
require "rax/analysis"

module Rax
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
  end
end
