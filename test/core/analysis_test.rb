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

    def test_definition_statements_are_picked_by_kind
      code = <<~RUBY
        require "json"
        def helper(x) = x * 2
        class Box; end
        module M; end
        class << self; def s = 1; end
        alias_method :h2, :helper
        LIMIT = 3
        A, B = 1, 2
        Point = Struct.new(:x)
        attr_accessor :thing
        private def hidden = 1
        data = [1, 2]
        puts data.sum
        Box.define_method(:dyn) { 1 }
        include Comparable
      RUBY
      lines = Analysis.definitions(code, []).map(&:line)
      assert_equal [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 14, 15], lines
    end

    def test_a_statement_holding_a_reported_definition_is_kept
      code = "x = 1\n[:a, :b].each do |n|\n  define_method(n) { n }\nend\ny = 2"
      assert_equal [2], Analysis.definitions(code, [], defined_lines: [3]).map(&:line)
    end

    def test_statements_after_the_error_line_never_ran
      code = "def a = 1\nraise 'x'\ndef b = 2"
      assert_equal [1], Analysis.definitions(code, [], error_line: 2).map(&:line)
    end

    def test_offsets_slice_the_statement_exactly
      code = "x = 1; def f = 2\n"
      s = Analysis.definitions(code, []).first
      assert_equal "def f = 2", code.byteslice(s.from, s.to - s.from)
      assert_equal "def f = 2", s.code
    end

    def test_offsets_are_bytes_in_multibyte_source
      code = "s = 'é'; def f = 'ü'\n"
      s = Analysis.definitions(code, []).first
      assert_equal "def f = 'ü'", code.byteslice(s.from, s.to - s.from).force_encoding("UTF-8")
    end

    # As Ruby's own error_highlight does: the dot and the name.
    def test_the_caret_points_at_the_method_name
      code = "name = 'a'\ntotal = name.lenght"
      call = Analysis.parse(code, []).value.breadth_first_search { _1.is_a?(Prism::CallNode) && _1.name == :lenght }
      assert_equal "    total = name.lenght\n                ^^^^^^^", Analysis.caret(code, [], call.node_id, "NoMethodError")
    end

    def test_an_unknown_node_gives_no_caret
      assert_nil Analysis.caret("x = 1", [], 99_999, "RuntimeError")
      assert_nil Analysis.caret("x = 1", [], nil, "RuntimeError")
      assert_nil Analysis.caret("x = 1", [], "3", "RuntimeError")
    end
  end
end
