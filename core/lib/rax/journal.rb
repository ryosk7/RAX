# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "rax/canonical_json"
require "rax/blob_store"

module Rax
  # An fsync or an anchor write failed (design 7.3): what was appended may
  # not be durable, so the session stops at once; nothing is retried as
  # success. Every later append raises it too.
  class JournalFailure < StandardError; end

  # The session's journal of record (design 7.2, 7.3): one CanonicalJSON
  # record per line with gapless sequence numbers and a per-record checksum.
  # Durable appends fsync the file and then write the anchor (the n and sum
  # of the last durable record), which lives outside the session directory.
  # Opening checks every line and the anchor: a journal shorter than its
  # anchor, or whose record at the anchor has another sum, was rolled back
  # or rewritten (JournalCorrupt); a torn last line beyond the anchor (a
  # crash in the middle of a write) is cut off and journaled. The caller
  # holds the session lock (Rax::Session), so this is the only writer.
  class Journal
    VERSION = 1
    RESERVED = %w[v n sid t at sum].freeze
    FILE = "journal.jsonl"

    attr_reader :blobs, :sid

    # Opens the journal in dir (the session directory), creating it when it
    # does not exist. clock returns the core's wall clock as a Time; it is
    # recorded in `at` only, never compared by replay.
    #
    # anchor: nil, or an object with #read -> [n, sum] or nil and
    # #write(n, sum) (Rax::Vault::Anchor). faults: a test hook called as
    # faults.call(point, n) at :before_write, :after_write, :fsync,
    # :after_fsync and :anchor; returning :torn at :before_write writes half
    # the line and calls it again with :torn.
    def self.open(dir, sid:, keys:, clock: -> { Time.now }, anchor: nil, faults: nil)
      new(dir, sid: sid, keys: keys, clock: clock, anchor: anchor, faults: faults)
    end

    def initialize(dir, sid:, keys:, clock:, anchor: nil, faults: nil)
      unless File.directory?(dir)
        FileUtils.mkdir_p(dir, mode: 0o700)
        File.open(File.dirname(dir), File::RDONLY) { |d| d.fsync }
      end
      @sid = sid
      @clock = clock
      @anchor = anchor
      @faults = faults
      @failed = nil
      @path = File.join(dir, FILE)
      @blobs = BlobStore.new(File.join(dir, "blobs"), keys)
      existing, torn = scan
      check_anchor(existing)
      created = !File.exist?(@path)
      File.truncate(@path, File.size(@path) - torn.bytesize) if torn
      @next_n = existing.length
      @file = File.open(@path, File::WRONLY | File::APPEND | File::CREAT | File::BINARY, 0o600)
      # Every line reaches the OS at once, so a crash of the core process
      # alone never loses one; only fsync makes it durable.
      @file.sync = true
      File.open(dir, File::RDONLY) { |d| d.fsync } if created
      append_durable(:tail_truncated, at_n: existing.length, bytes: torn.bytesize) if torn
    end

    # Appends a record; it becomes durable with the next durable append.
    # Returns the record as written (String keys).
    def append(type, **fields)
      raise JournalFailure, "the journal failed earlier (#{@failed}); the session must stop" if @failed

      record = build(type, fields)
      line = CanonicalJSON.generate(record) + "\n"
      if @faults&.call(:before_write, @next_n) == :torn
        @file.write(line.byteslice(0, line.bytesize / 2))
        @faults.call(:torn, @next_n)
      end
      @file.write(line)
      @faults&.call(:after_write, @next_n)
      @next_n += 1
      record
    end

    # Appends a record, fsyncs the journal and writes the anchor before
    # returning (design 7.3).
    def append_durable(type, **fields)
      record = append(type, **fields)
      durable!(record)
      record
    end

    # Every blob a record names exists and matches its name (recovery,
    # design 7.5 step 1). Raises JournalCorrupt.
    def verify_blobs!
      records.each do |record|
        record.each do |field, value|
          @blobs.get(value) if field.end_with?("_ref") && value.is_a?(String)
        end
      end
      true
    end

    def failed?
      !@failed.nil?
    end

    # Every record in order, each checked: it parses, re-serializes to the
    # same bytes, its sum matches and n follows the previous one. Any defect
    # is JournalCorrupt.
    def records
      return [] unless File.exist?(@path)

      File.binread(@path).each_line.with_index.map do |line, index|
        parse_line(line, index)
      end
    end

    def close
      @file.close
    end

    def closed?
      @file.closed?
    end

    private

    def durable!(record)
      begin
        @faults&.call(:fsync, record["n"])
        @file.fsync
      rescue SystemCallError, IOError => e
        @failed = "fsync: #{e.class}"
        raise JournalFailure, "fsync of the journal failed (#{e.class}); the session must stop"
      end
      @faults&.call(:after_fsync, record["n"])
      return unless @anchor

      begin
        @faults&.call(:anchor, record["n"])
        @anchor.write(record["n"], record["sum"])
      rescue SystemCallError, IOError => e
        @failed = "anchor: #{e.class}"
        raise JournalFailure, "writing the journal's anchor failed (#{e.class}); the session must stop"
      end
    end

    # The complete records and a torn last line (bytes without a newline),
    # or nil. A defect anywhere else is JournalCorrupt.
    def scan
      return [[], nil] unless File.exist?(@path)

      lines = File.binread(@path).each_line.to_a
      torn = lines.last&.end_with?("\n") == false ? lines.pop : nil
      [lines.each_with_index.map { |line, index| parse_line(line, index) }, torn]
    end

    def check_anchor(existing)
      anchored = @anchor&.read
      return unless anchored

      n, sum = anchored
      if existing.length <= n
        raise JournalCorrupt, "the journal has #{existing.length} records but its anchor names record #{n}: it was " \
                              "rolled back or cut"
      end
      raise JournalCorrupt, "record #{n} does not match the anchor: the journal was rewritten" unless existing[n]["sum"] == sum
    end

    def build(type, fields)
      record = {}
      fields.each do |key, value|
        name = key.to_s
        raise ArgumentError, "#{name} is a reserved record field" if RESERVED.include?(name)

        record[name] = value
      end
      record.merge!(
        "v" => VERSION, "n" => @next_n, "sid" => @sid, "t" => type.to_s,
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
