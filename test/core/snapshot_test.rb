# frozen_string_literal: true

require "test_helper"
require "rws/snapshot"

module RWS
  class SnapshotTest < Minitest::Test
    def test_a_snapshot_is_read_back_as_written
      packs = { 3 => "\x00\nRWS2".b, 7 => "".b }
      read = Snapshot.load(Snapshot.new(image: "\x04\x08\n".b, packs: packs, about: "{\"é\":1}\n").parts.map(&:b).join)
      assert_equal ["\x04\x08\n".b, packs, "{\"é\":1}\n"], [read.image, read.packs, read.about]
    end

    # What rws wrote before there were packs.
    def test_a_bare_image_is_a_snapshot
      read = Snapshot.load("\x04\bimage".b)
      assert_equal ["\x04\bimage".b, {}, nil], [read.image, read.packs, read.about]
    end

    def test_a_snapshot_that_is_cut_off_is_refused
      bytes = Snapshot.new(image: "abc", packs: { 1 => "defg" }, about: "{}").parts.join.b
      assert_raises(ArgumentError) { Snapshot.load(bytes[0..-2]) }
    end
  end
end
