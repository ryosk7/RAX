# frozen_string_literal: true

require "fileutils"
require "rax/keyed"

module Rax
  # The journal is corrupt or a blob does not match its name (design §7.2).
  class JournalCorrupt < StandardError; end

  # Content-addressed value bodies of one session (design §4.10, §7.1). A
  # blob's name is Keyed.blob_name of its bytes, so an edited blob is
  # detected on read. Writes follow design §7.3 step 1: temp file, fsync,
  # rename, fsync of the blob directory, so a record that references a
  # blob is only appended after the blob is durable.
  class BlobStore
    NAME = /\A[0-9a-f]{64}\z/

    attr_reader :dir

    def initialize(dir, keys)
      @dir = dir
      @keys = keys
      return if File.directory?(dir)

      FileUtils.mkdir_p(dir, mode: 0o700)
      fsync_dir(File.dirname(dir))
    end

    # Stores the bytes and returns their name. Storing the same bytes again
    # is a no-op returning the same name.
    def put(bytes)
      name = Keyed.blob_name(@keys, bytes)
      path = File.join(@dir, name)
      return name if File.exist?(path)

      tmp = "#{path}.tmp"
      File.open(tmp, File::WRONLY | File::CREAT | File::TRUNC | File::BINARY, 0o600) do |f|
        f.write(bytes.b)
        f.fsync
      end
      File.rename(tmp, path)
      fsync_dir(@dir)
      name
    end

    # The bytes of a blob, binary. A missing blob, a malformed name or bytes
    # that no longer hash to the name are JournalCorrupt.
    def get(name)
      raise JournalCorrupt, "malformed blob name" unless name.is_a?(String) && NAME.match?(name)

      path = File.join(@dir, name)
      raise JournalCorrupt, "missing blob #{name}" unless File.file?(path)

      bytes = File.binread(path)
      raise JournalCorrupt, "blob #{name} does not match its name" unless Keyed.blob_name(@keys, bytes) == name

      bytes
    end

    private

    def fsync_dir(path)
      File.open(path, File::RDONLY) { |d| d.fsync }
    end
  end
end
