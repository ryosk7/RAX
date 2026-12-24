# frozen_string_literal: true

require "test_helper"
require "rws/terminal"

module RWS
  class TerminalTest < Minitest::Test
    def test_controls_and_format_characters_are_shown_escaped
      assert_equal "a\\e[2Jb\\r\\u{7}\\u{202e}c\td\n", Terminal.sanitize("a\e[2Jb\r\a\u202ec\td\n")
    end

    def test_invalid_utf8_becomes_a_question_mark
      assert_equal "a?b", Terminal.sanitize("a\xFFb".b)
    end
  end
end
