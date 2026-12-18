# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "rax/journal"
require "rax/session_keys"

module Rax
  class JournalTest < Minitest::Test
    KEYS = SessionKeys.generate
    CLOCK = -> { Time.utc(2026, 12, 16, 10, 0, 0.123r) }

    def with_journal
      Dir.mktmpdir do |root|
        dir = File.join(root, "sessions", "s1")
        FileUtils.mkdir_p(File.dirname(dir))
        journal = Journal.open(dir, sid: "s1", epoch: "ep_x", keys: KEYS, clock: CLOCK)
        begin
          yield journal, dir
        ensure
          journal.close
        end
      end
    end

    def test_records_have_the_format_of_design_7_2
      with_journal do |journal, dir|
        journal.append_durable("user_message", text_ref: "a" * 64)
        journal.append("observation", tool_use_id: "toolu_1", content_ref: "b" * 64)
        lines = File.binread(File.join(dir, "journal.jsonl")).lines
        assert_equal 2, lines.length
        first = JSON.parse(lines[0])
        assert_equal({ "v" => 1, "n" => 0, "sid" => "s1", "epoch" => "ep_x", "t" => "user_message",
                       "at" => "2026-12-16T10:00:00.123Z", "text_ref" => "a" * 64 }, first.except("sum"))
        assert_equal CanonicalJSON.generate(first) + "\n", lines[0]
        assert_equal "sha256:" + Digest::SHA256.hexdigest(CanonicalJSON.generate(first.except("sum"))), first["sum"]
        assert_equal [0, 1], journal.records.map { |r| r["n"] }
      end
    end

    def test_reopening_continues_the_sequence
      Dir.mktmpdir do |root|
        dir = File.join(root, "s")
        journal = Journal.open(dir, sid: "s", epoch: "e", keys: KEYS, clock: CLOCK)
        journal.append_durable("user_message", text_ref: "x")
        journal.close
        journal = Journal.open(dir, sid: "s", epoch: "e", keys: KEYS, clock: CLOCK)
        journal.append_durable("user_message", text_ref: "y")
        assert_equal [0, 1], journal.records.map { |r| r["n"] }
        journal.close
      end
    end

    def test_reserved_fields_are_refused
      with_journal do |journal, _|
        assert_raises(ArgumentError) { journal.append("x", sum: "forged") }
        assert_raises(ArgumentError) { journal.append("x", n: 7) }
      end
    end

    def test_damage_is_journal_corrupt
      with_journal do |journal, dir|
        journal.append_durable("user_message", text_ref: "x")
        journal.append_durable("user_message", text_ref: "y")
        path = File.join(dir, "journal.jsonl")
        good = File.binread(path)
        { "edited value" => good.sub('"x"', '"z"'),
          "removed line" => good.lines[1],
          "torn line" => good.chomp,
          "not canonical" => good.sub('{"', '{ "') }.each do |what, bytes|
          File.binwrite(path, bytes)
          assert_raises(JournalCorrupt, what) { journal.records }
        end
      end
    end

    def test_blob_store_round_trip_and_tamper_detection
      with_journal do |journal, _|
        name = journal.blobs.put("hello \u65e5".b)
        assert_equal Keyed.blob_name(KEYS, "hello \u65e5".b), name
        assert_equal "hello \u65e5".b, journal.blobs.get(name)
        assert_equal name, journal.blobs.put("hello \u65e5".b)
        path = File.join(journal.blobs.dir, name)
        assert_equal 0o600, File.stat(path).mode & 0o777
        File.chmod(0o600, path)
        File.binwrite(path, "edited")
        assert_raises(JournalCorrupt) { journal.blobs.get(name) }
        assert_raises(JournalCorrupt) { journal.blobs.get("0" * 64) }
        assert_raises(JournalCorrupt) { journal.blobs.get("../journal.jsonl") }
      end
    end
  end
end
