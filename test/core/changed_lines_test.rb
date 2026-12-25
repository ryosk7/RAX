# frozen_string_literal: true

require "test_helper"
require "rws/changed_lines"

module RWS
  class ChangedLinesTest < Minitest::Test
    def groups(*files) = ChangedLines.groups(files)

    def test_a_change_made_in_many_places_is_one_group
      files = (1..30).map { |i| ["f#{i}", "a\n  'first' => #{i},\nz\n", "a\n  'start' => #{i},\nz\n"] }
      odd = ["odd", "a\n  'first' => 0,\n", "a\n  start => 0,\n"]
      found = groups(*files, odd)
      assert_equal [["first", "start", 30, 30], ["'first'", "start", 1, 1]], found.map { [_1.from, _1.to, _1.places.size, _1.files] }
      assert_equal ["f1", 2], found[0].places[0].then { [_1.path, _1.line] }
    end

    def test_lines_put_in_and_taken_out
      found = groups(["f", "a\nb\nc\nd\n", "a\nx\ny\nb\nd\n"])
      assert_equal [[2, [], %w[x y]], [5, ["c"], []]], found.flat_map(&:places).map { [_1.line, _1.removed, _1.added] }
    end

    def test_what_is_not_text_is_left_out
      assert_empty groups(["b", "\xFF\x00", "\xFE\x00"], ["same", "a\n", "a\n"])
    end

    # Putting the added lines in the place of the removed ones gives the new text, whatever the two are.
    def test_the_stretches_make_one_text_from_the_other
      random = Random.new(5)
      400.times do
        size = random.rand(0..40)
        words = random.rand(2..30)
        a = Array.new(size) { random.rand(words).to_s }
        b = a.dup
        random.rand(0..8).times do
          at = random.rand(0..b.size)
          random.rand(2).zero? ? b.insert(at, random.rand(words).to_s) : b.delete_at(at)
        end
        b.shuffle!(random: random) if random.rand(10).zero?
        made = []
        from = 0
        ChangedLines.hunks(a, b).each do |line, removed, added|
          same = line - made.size
          made.concat(a[from, same])
          from += same
          assert_equal removed, a[from, removed.size]
          from += removed.size
          made.concat(added)
        end
        assert_equal b, made + a[from..]
      end
    end
  end
end
