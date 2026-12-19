# frozen_string_literal: true

require "test_helper"
require "open3"

# The person's decisions are kept as Ruby in .rax/decisions.rb, which every session of this project loads. This checks
# what the file states: ids in order with no gap, known statuses, earlier decisions in `replaces`, and that every
# decision the repository names exists.
class DecisionsTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)

  def setup
    load File.join(ROOT, ".rax", "decisions.rb") unless defined?(::Decisions)
  end

  def test_ids_run_in_order_with_no_gap
    ids = Decisions.all.map(&:id)
    assert_equal (1..ids.size).map { format("D-%04d", _1) }, ids
  end

  def test_each_decision_is_complete
    Decisions.all.each do |d|
      assert_match(/\A2026-\d\d-\d\d\z/, d.date, d.id)
      refute_empty d.headline, d.id
      assert d.text.end_with?("\n"), d.id
      d.replaces.each_key { |earlier| assert_operator earlier, :<, d.id, "#{d.id} replaces a later #{earlier}" }
    end
    assert_includes Decisions["D-0026"].replaced_by.keys, "D-0027"
    assert_equal "superseded", Decisions["D-0014"].status
  end

  def test_every_decision_the_repository_names_exists
    names, = Open3.capture2("git", "-C", ROOT, "ls-files", "-z")
    known = Decisions.all.map(&:id)
    missing = names.split("\0").flat_map do |name|
      path = File.join(ROOT, name)
      next [] unless File.file?(path)

      text = File.binread(path).force_encoding(Encoding::UTF_8).scrub
      text.scan(/\bD-\d{4}\b/).uniq.reject { known.include?(_1) }.map { "#{name}: #{_1}" }
    end
    assert_empty missing
  end
end
