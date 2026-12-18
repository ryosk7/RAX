# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "rax/canonical_json"
require "rax/blob_store"

module Rax
  # The session's journal of record, minimal form of core/S2 (design §4.10,
  # §7.2): one CanonicalJSON record per line with gapless sequence numbers
  # and a per-record checksum. Durable appends fsync the file. Locking, the
  # anchor, verify! with the last-line rule and fsync-failure handling are
  # core/S9; this writer assumes it is the only one.
  class Journal
    VERSION = 1
    RESERVED = %w[v n sid epoch t at sum].freeze
    FILE = "journal.jsonl"

    attr_reader :blobs, :sid, :epoch

    # Opens the journal in dir (the session directory), creating it when it
    # does not exist. clock returns the core's wall clock as a Time; it is
    # recorded in `at` only, never compared by replay.
    def self.open(dir, sid:, epoch:, keys:, clock: -> { Time.now })
      new(dir, sid: sid, epoch: epoch, keys: keys, clock: clock)
    end

    def initialize(dir, sid:, epoch:, keys:, clock:)
      unless File.directory?(dir)
        FileUtils.mkdir_p(dir, mode: 0o700)
        File.open(File.dirname(dir), File::RDONLY) { |d| d.fsync }
      end
      @sid = sid
      @epoch = epoch
      @clock = clock
      @path = File.join(dir, FILE)
      @blobs = BlobStore.new(File.join(dir, "blobs"), keys)
      @next_n = records.length
      created = !File.exist?(@path)
      @file = File.open(@path, File::WRONLY | File::APPEND | File::CREAT | File::BINARY, 0o600)
      # Every line reaches the OS at once, so a crash of the core process
      # alone never loses one; only fsync makes it durable.
      @file.sync = true
      File.open(dir, File::RDONLY) { |d| d.fsync } if created
    end

    # Appends a record; it becomes durable with the next durable append.
    # Returns the record as written (String keys).
    def append(type, **fields)
      record = build(type, fields)
      @file.write(CanonicalJSON.generate(record) + "\n")
      @next_n += 1
      record
    end

    # Appends a record and fsyncs the journal before returning (design §7.3
    # norm 3).
    def append_durable(type, **fields)
      record = append(type, **fields)
      @file.fsync
      record
    end

    # Every record in order, each checked: it parses, re-serializes to the
    # same bytes, its sum matches and n follows the previous one. Any defect
    # is JournalCorrupt (the torn-last-line rule is core/S9).
    def records
      return [] unless File.exist?(@path)

      File.binread(@path).each_line.with_index.map do |line, index|
        parse_line(line, index)
      end
    end

    def close
      @file.close
    end

    private

    def build(type, fields)
      record = {}
      fields.each do |key, value|
        name = key.to_s
        raise ArgumentError, "#{name} is a reserved record field" if RESERVED.include?(name)

        record[name] = value
      end
      record.merge!(
        "v" => VERSION, "n" => @next_n, "sid" => @sid, "epoch" => @epoch, "t" => type.to_s,
        "at" => @clock.call.utc.strftime("%Y-%m-%dT%H:%M:%S.%LZ"),
      )
      record["sum"] = self.class.sum(record)
      record
    end

    def parse_line(line, index)
      raise JournalCorrupt, "record #{index} has no newline" unless line.end_with?("\n")

      body = line.chomp
      record = begin
        JSON.parse(body)
      rescue JSON::ParserError
        raise JournalCorrupt, "record #{index} is not JSON"
      end
      raise JournalCorrupt, "record #{index} is not an object" unless record.is_a?(Hash)
      raise JournalCorrupt, "record #{index} is not canonical" unless CanonicalJSON.generate(record) == body.b.force_encoding(Encoding::UTF_8)
      raise JournalCorrupt, "record #{index} has n=#{record["n"].inspect}" unless record["n"] == index

      sum = record.delete("sum")
      raise JournalCorrupt, "record #{index} checksum mismatch" unless sum == self.class.sum(record)

      record["sum"] = sum
      record
    end

    def self.sum(record_without_sum)
      "sha256:" + Digest::SHA256.hexdigest(CanonicalJSON.generate(record_without_sum))
    end
  end
end
