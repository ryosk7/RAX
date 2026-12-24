# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "rws/canonical_json"
require "rws/blob_store"

module RWS
  # An fsync failed: what was appended may not be durable, so the session
  # stops at once; nothing is retried as success. Every later append raises
  # it too.
  class JournalFailure < StandardError; end

  # A project's journal of record (design 8.2): one CanonicalJSON record per
  # line with gapless sequence numbers and a per-record checksum. Opening
  # checks every line; a torn last line (a crash in the middle of a write) is
  # cut off and the cut is journaled. The caller holds the project's lock, so
  # this is the only writer.
  class Journal
    VERSION = 1
    RESERVED = %w[v n t at sum].freeze
    FILE = "journal.jsonl"

    attr_reader :blobs

    # Opens the journal in dir (the project's directory), creating it when it
    # does not exist. clock returns the host's wall clock as a Time; it is
    # recorded in `at` only.
    #
    # faults: a test hook called as faults.call(point, n) at :before_write,
    # :after_write, :fsync and :after_fsync; returning :torn at :before_write
    # writes half the line and calls it again with :torn.
    def self.open(dir, clock: -> { Time.now }, faults: nil)
      new(dir, clock: clock, faults: faults)
    end

    # The complete records of the journal in dir, checked, without writing anything: a torn last line is
    # left alone. For a session that does not own the project (design 8.6).
    def self.read(dir)
      path = File.join(dir, FILE)
      return [] unless File.exist?(path)

      lines = File.binread(path).each_line.to_a
      lines.pop unless lines.last.nil? || lines.last.end_with?("\n")
      lines.each_with_index.map { |line, index| parse_line(line, index) }
    end

    def initialize(dir, clock:, faults: nil)
      unless File.directory?(dir)
        FileUtils.mkdir_p(dir, mode: 0o700)
        File.open(File.dirname(dir), File::RDONLY) { |d| d.fsync }
      end
      @clock = clock
      @faults = faults
      @failed = nil
      @path = File.join(dir, FILE)
      @blobs = BlobStore.new(File.join(dir, "blobs"))
      existing, torn = scan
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

    # Appends a record and fsyncs the journal before returning.
    def append_durable(type, **fields)
      record = append(type, **fields)
      durable!(record)
      record
    end

    # Every blob a record names exists and matches its name. Raises
    # JournalCorrupt.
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
    end

    # The complete records and a torn last line (bytes without a newline),
    # or nil. A defect anywhere else is JournalCorrupt.
    def scan
      return [[], nil] unless File.exist?(@path)

      lines = File.binread(@path).each_line.to_a
      torn = lines.last&.end_with?("\n") == false ? lines.pop : nil
      [lines.each_with_index.map { |line, index| parse_line(line, index) }, torn]
    end

    def build(type, fields)
      record = {}
      fields.each do |key, value|
        name = key.to_s
        raise ArgumentError, "#{name} is a reserved record field" if RESERVED.include?(name)

        record[name] = value
      end
      record.merge!(
        "v" => VERSION, "n" => @next_n, "t" => type.to_s,
        "at" => @clock.call.utc.strftime("%Y-%m-%dT%H:%M:%S.%LZ"),
      )
      record["sum"] = self.class.sum(record)
      record
    end

    def parse_line(line, index) = self.class.parse_line(line, index)

    def self.parse_line(line, index)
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
      raise JournalCorrupt, "record #{index} checksum mismatch" unless sum == sum(record)

      record["sum"] = sum
      record
    end

    def self.sum(record_without_sum)
      "sha256:" + Digest::SHA256.hexdigest(CanonicalJSON.generate(record_without_sum))
    end
  end
end
