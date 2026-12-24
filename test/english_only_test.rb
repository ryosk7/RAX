# frozen_string_literal: true

require "test_helper"
require "open3"

module RWS
  # Everything in the repository is English (AGENTS.md); reports to the person
  # are not part of it. Any Hiragana, Katakana or CJK ideograph in a tracked
  # text file fails, whatever tool wrote it.
  class EnglishOnlyTest < Minitest::Test
    JAPANESE = /[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uff66-\uff9f]/
    ROOT = File.expand_path("..", __dir__)

    def test_tracked_files_hold_no_japanese
      names, status = Open3.capture2("git", "-C", ROOT, "ls-files", "-z")
      skip "not a git checkout" unless status.success?

      hits = names.split("\0").filter_map do |name|
        path = File.join(ROOT, name)
        next unless File.file?(path)

        text = File.binread(path).force_encoding(Encoding::UTF_8)
        next unless text.valid_encoding?

        line = text.each_line.with_index(1).find { |l, _| l.match?(JAPANESE) }
        "#{name}:#{line[1]}" if line
      end
      assert_empty hits, "Japanese text in the repository; write it in English"
    end
  end
end
