# frozen_string_literal: true

require "digest"

module Rax
  # Deterministic digest of a directory tree.
  #
  # The identity of an epoch must come from content digests of its trees,
  # not from version strings (design §7.9: the bundle's Ruby install, the
  # gem directory, and later the guest/ and helper/ trees). +of+ is a
  # function of the tree's paths, types, exec bits, contents and symlink
  # targets only (guarantee G1): it does not cover mtimes, owners, groups,
  # other permission bits, inode numbers, or the name of the root directory
  # itself.
  #
  # Record format (pinned by a known-answer test; a change of the encoding
  # is a deliberate act, because the digests are storage keys under
  # bundles/ and parts of the epoch_id):
  #
  #   stream   record_1 || record_2 || ...   records sorted by path bytes
  #   record   tag || be32(path_len) || path || suffix
  #     tag "D" (directory)  suffix: empty
  #     tag "F" (file)       suffix: exec_flag || sha256_hex
  #                          exec_flag is "1" if any of mode & 0o111 is
  #                          set, else "0"; sha256_hex is the 64 ASCII
  #                          lowercase hex digits of the file's contents
  #     tag "S" (symlink)    suffix: be32(target_len) || target
  #
  #   be32(n) big-endian 32-bit unsigned encoding of n
  #
  # The length prefixes make the stream self-delimiting: a path may contain
  # any byte (including "/" and NUL) without colliding with another tree's
  # records, so no two different trees produce the same stream.
  #
  # Symlinks are never followed (guarantee G3): a symlink entry is hashed by
  # its target string, and nothing below the root is read through a symlink.
  # The root itself is followed when it is a symlink to a directory: the
  # caller chose that path, and +File.directory?+ (stat) accepts it.
  #
  # File contents are read in chunks (Digest::SHA256#file), so a large tree
  # is never loaded into memory at once.
  module TreeDigest
    class Error < StandardError; end

    TAG_DIRECTORY = "D"
    TAG_FILE = "F"
    TAG_SYMLINK = "S"

    # The digest of the tree rooted at +dir+: "sha256:" plus the lowercase
    # hex SHA-256 of the record stream. Raises Error when +dir+ does not
    # exist, is not a directory (after following the root), or the tree
    # holds an entry that is neither a directory, a regular file nor a
    # symlink (FIFO, socket, device, ...). An unreadable file raises the
    # underlying Errno.
    def self.of(dir)
      unless File.directory?(dir)
        raise Error, "TreeDigest: #{dir.inspect} is not a directory"
      end
      records = []
      collect(dir, "", records)
      records.sort! { |a, b| a[0] <=> b[0] }
      digest = Digest::SHA256.new
      records.each { |_path, record| digest.update(record) }
      ("sha256:" + digest.hexdigest).freeze
    end

    # Collect the records of everything below +dir+; +parent_rel+ is the
    # relative byte path of +dir+'s parent entries ("": dir is the root).
    def self.collect(dir, parent_rel, records)
      Dir.children(dir).each do |name|
        path = File.join(dir, name)
        rel = parent_rel.empty? ? name.b : parent_rel + "/" + name.b
        stat = File.lstat(path)
        if stat.directory?
          records << [rel, record(TAG_DIRECTORY, rel, "")]
          collect(path, rel, records)
        elsif stat.file?
          exec = (stat.mode & 0o111).zero? ? "0" : "1"
          records << [rel, record(TAG_FILE, rel, exec + Digest::SHA256.file(path).hexdigest)]
        elsif stat.symlink?
          target = File.readlink(path).b
          records << [rel, record(TAG_SYMLINK, rel, [target.bytesize].pack("N") + target)]
        else
          raise Error, "TreeDigest: #{path.inspect} is not a directory, file or symlink"
        end
      end
    end

    def self.record(tag, rel, suffix)
      (tag + [rel.bytesize].pack("N") + rel + suffix).b
    end
    private_class_method :collect, :record
  end
end
