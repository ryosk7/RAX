# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require "rax/tree_digest"

module Rax
  # Covers the acceptance criteria of the spec "Deterministic tree digests
  # and the epoch descriptor", TreeDigest part: the digest is a function of
  # the tree's paths, types, exec bits, contents and symlink targets only
  # (guarantee G1), symlinks are never followed (G3), and the record format
  # is pinned by a known answer.
  class TreeDigestTest < Minitest::Test
    # The known answer of the small tree below, computed independently
    # (outside of Rax) from the documented record format in
    # core/lib/rax/tree_digest.rb:
    #
    #   "D" be32(1) "l"
    #   "F" be32(3) "n/a" "0" sha256("hello")
    #   "F" be32(3) "n/b" "1" sha256("world")
    #   "D" be32(1) "n"
    #   "S" be32(3) "l/n" be32(3) "n/a"
    #
    # with the records sorted by path bytes (l < l/n < n < n/a < n/b). A
    # change to the encoding changes this value.
    KNOWN_TREE_DIGEST =
      "sha256:ca64d05d72f564e03b6ac83e555c170a108565fec7eb9d2acb5c8358faa6347d"

    def test_known_answer
      Dir.mktmpdir do |dir|
        mkdir_p(File.join(dir, "n"))
        write_file(File.join(dir, "n", "a"), "hello")
        write_file(File.join(dir, "n", "b"), "world")
        chmod 0o755, File.join(dir, "n", "b")
        mkdir_p(File.join(dir, "l"))
        File.symlink("n/a", File.join(dir, "l", "n"))
        assert_equal KNOWN_TREE_DIGEST, Rax::TreeDigest.of(dir)
      end
    end

    def test_independent_of_creation_order
      Dir.mktmpdir do |a|
        Dir.mktmpdir do |b|
          [a, b].each_with_index do |dir, i|
            names = %w[one two three four five]
            names = names.rotate(i) if i.positive?
            names.each do |name|
              write_file(File.join(dir, name), "content #{name}")
            end
          end
          assert_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b)
        end
      end
    end

    def test_sensitive_to_every_covered_property
      base = ->(dir) do
        FileUtils.rm_rf(Dir.children(dir).map { |c| File.join(dir, c) })
        mkdir_p(File.join(dir, "sub"))
        write_file(File.join(dir, "file"), "data")
        write_file(File.join(dir, "sub", "inner"), "inner")
        File.symlink("file", File.join(dir, "link"))
      end
      Dir.mktmpdir do |a|
        Dir.mktmpdir do |b|
          base.call(a)
          base.call(b)
          assert_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b)

          write_file(File.join(b, "file"), "datA") # different bytes
          refute_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b), "changing a file's bytes"
          base.call(b)

          write_file(File.join(b, "empty"), "") # empty file added
          refute_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b), "adding an empty file"
          File.delete(File.join(b, "empty"))

          mkdir_p(File.join(b, "empty_dir")) # empty directory added
          refute_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b), "adding an empty directory"
          Dir.rmdir(File.join(b, "empty_dir"))

          File.rename(File.join(b, "file"), File.join(b, "file_renamed")) # rename
          refute_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b), "renaming a file"
          File.rename(File.join(b, "file_renamed"), File.join(b, "file"))

          chmod 0o755, File.join(b, "file") # made executable
          refute_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b), "turning a file executable"
          chmod 0o644, File.join(b, "file")

          File.delete(File.join(b, "link"))
          File.symlink("other", File.join(b, "link")) # different symlink target
          refute_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b), "changing a symlink's target"
        end
      end
    end

    def test_insensitive_to_mtime_and_non_exec_bits
      Dir.mktmpdir do |a|
        Dir.mktmpdir do |b|
          [a, b].each do |dir|
            write_file(File.join(dir, "file"), "data")
          end
          assert_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b)

          future = Time.now + 3600
          File.utime(future, future, File.join(a, "file"))
          chmod 0o600, File.join(a, "file") # 0644 -> 0600: non-exec bits only
          assert_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b)

          chmod 0o700, File.join(a, "file") # a new exec bit: covered
          refute_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b)
        end
      end
    end

    def test_symlink_pointing_outside_is_hashed_by_target_and_never_followed
      Dir.mktmpdir do |dir|
        write_file(File.join(dir, "real"), "data")
        Dir.mktmpdir do |outside|
          # A large file the digest must never read.
          large = File.join(outside, "large")
          File.open(large, "wb") { |f| f.write("x" * (10 * 1024 * 1024)) }

          File.symlink(large, File.join(dir, "to_large"))
          File.symlink("/nonexistent/rax-tree-digest-test", File.join(dir, "to_unreadable"))
          File.symlink("../outside", File.join(dir, "relative_outside"))

          # Must succeed: none of the targets is followed.
          assert_match(/\Asha256:[0-9a-f]{64}\z/, Rax::TreeDigest.of(dir))

          # The digest depends on the target strings: retargeting changes it
          # even when both targets are equally unfollowable.
          first = Rax::TreeDigest.of(dir)
          File.delete(File.join(dir, "to_large"))
          File.symlink("/nonexistent/another-target", File.join(dir, "to_large"))
          refute_equal first, Rax::TreeDigest.of(dir)
        end
      end
    end

    # A symlink to a directory is one entry (its target string): changing,
    # adding or removing files inside the target directory, which lies
    # outside the tree, leaves the digest unchanged.
    def test_symlinked_directory_is_not_recursed
      Dir.mktmpdir do |outside|
        write_file(File.join(outside, "inner"), "inner")
        Dir.mktmpdir do |dir|
          write_file(File.join(dir, "file"), "data")
          File.symlink(outside, File.join(dir, "alias_dir"))
          before = Rax::TreeDigest.of(dir)

          write_file(File.join(outside, "inner"), "changed")
          write_file(File.join(outside, "added"), "added")
          mkdir_p(File.join(outside, "sub"))
          assert_equal before, Rax::TreeDigest.of(dir), "files inside a symlinked directory must not be hashed"

          File.unlink(File.join(outside, "inner"))
          assert_equal before, Rax::TreeDigest.of(dir)
        end
      end
    end

    def test_path_with_newline_does_not_collide_with_two_entries
      Dir.mktmpdir do |a|
        Dir.mktmpdir do |b|
          # Tree a: one file named "a\nb". Tree b: files "a" and "b", whose
          # names concatenated with a newline separator read as "a\nb" -
          # the collision the record encoding must rule out.
          write_file(File.join(a, "a\nb"), "x")
          write_file(File.join(b, "a"), "x")
          write_file(File.join(b, "b"), "x")
          refute_equal Rax::TreeDigest.of(a), Rax::TreeDigest.of(b)
        end
      end
    end

    def test_fifo_raises
      Dir.mktmpdir do |dir|
        File.mkfifo(File.join(dir, "pipe"))
        e = assert_raises(Rax::TreeDigest::Error) { Rax::TreeDigest.of(dir) }
        assert_includes e.message, "pipe"
      end
    end

    def test_missing_and_non_directory_root_raise
      assert_raises(Rax::TreeDigest::Error) { Rax::TreeDigest.of("/nonexistent/rax-tree-digest-test") }
      Dir.mktmpdir do |dir|
        file = File.join(dir, "file")
        write_file(file, "data")
        assert_raises(Rax::TreeDigest::Error) { Rax::TreeDigest.of(file) }
      end
    end

    def test_root_symlink_to_directory_is_followed
      Dir.mktmpdir do |real|
        write_file(File.join(real, "file"), "data")
        Dir.mktmpdir do |dir|
          link = File.join(dir, "root_link")
          File.symlink(real, link)
          assert_equal Rax::TreeDigest.of(real), Rax::TreeDigest.of(link)
        end
      end
    end

    def test_unreadable_file_raises_errno
      skip "running as root: file modes cannot make a file unreadable" if Process.uid.zero?

      Dir.mktmpdir do |dir|
        file = File.join(dir, "secret")
        write_file(file, "data")
        chmod 0, file
        begin
          assert_raises(Errno::EACCES) { Rax::TreeDigest.of(dir) }
        ensure
          chmod 0o644, file
        end
      end
    end

    def test_result_is_frozen_and_prefixed
      Dir.mktmpdir do |dir|
        digest = Rax::TreeDigest.of(dir)
        assert digest.frozen?
        assert_equal "sha256", digest[0, 6]
        assert_equal 71, digest.bytesize
      end
    end

    private

    def mkdir_p(path)
      FileUtils.mkdir_p(path)
    end

    def write_file(path, content)
      File.binwrite(path, content)
    end

    def chmod(mode, path)
      File.chmod(mode, path)
    end
  end
end
