# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "rax/epoch_bundle"

module Rax
  # Covers the acceptance criteria of the spec "Build immutable epoch
  # bundles with a pinned Ruby and vendored gems": the bundle's Ruby, run
  # through ruby_command with a cleared environment, loads the requested
  # gem versions from inside the bundle (guarantee G2); the bundle's
  # directory name is the digest of its full content and open refuses a
  # bundle whose content no longer matches (G1); a failed build leaves no
  # partial bundle (G3).
  #
  # One real bundle is built once per test run, from the pinned Ruby the
  # tests run under, into a temp store, and shared across the tests. A
  # second build inside a Dir.mktmpdir block verifies the block's implicit
  # cleanup (criterion 7).
  class EpochBundleTest < Minitest::Test
    PREFIX = File.expand_path(RbConfig::CONFIG["prefix"])
    GEMS = { "json" => "2.21.2", "prism" => "1.9.0" }.freeze
    # The versions the pinned Ruby's standard library loads with
    # --disable-gems (the skew the bundle removes, criterion 2): a future
    # change of the pinned Ruby shifts them and this assertion fails loudly.
    STDLIB_VERSIONS = { "json" => "2.18.0", "prism" => "1.8.1" }.freeze

    def self.bundle
      @bundle ||= build_shared
    end

    def self.store
      @store
    end

    def self.prefix
      PREFIX
    end

    # Delete the store when the process exits (spec: "delete it
    # afterwards, restoring the write bits first"). Minitest has no
    # per-class after-all hook, so this uses Minitest.after_run, which the
    # verify entrypoint (all test files in one process) runs once at exit.
    def self.cleanup_store
      store, @store = @store, nil
      return unless store
      make_writable(store)
      FileUtils.rm_rf(store)
      # rm_rf swallows StandardError by default, but the spec requires the
      # store to be gone, so fail if it is not.
      raise "epoch bundle test store was not deleted: #{store}" if File.exist?(store)
    end

    def self.build_shared
      @store = Dir.mktmpdir("rax-epoch-bundle-test-")
      @bundle = Rax::EpochBundle.build(ruby_prefix: PREFIX, gems: GEMS, store: @store)
    end

    # Restore the write bits the build removed from the bundle's files, so
    # the store can be deleted (spec: "delete it afterwards, restoring the
    # write bits first"). The build leaves the directories writable.
    def self.make_writable(dir)
      queue = [dir]
      while (current = queue.shift)
        Dir.children(current).each do |name|
          entry = File.join(current, name)
          stat = File.lstat(entry)
          next if stat.symlink?
          stat.directory? ? queue << entry : File.chmod(stat.mode | 0o222, entry)
        end
      end
    end

    Minitest.after_run { cleanup_store }

    # Criterion 1: ruby_command + ["-e", ...], run with a cleared
    # environment, loads json 2.21.2 and prism 1.9.0, and every loaded
    # json/prism feature path lies inside the bundle.
    def test_bundle_ruby_loads_the_vendored_gem_versions
      b = self.class.bundle
      script = <<~'EOS'
        require "json"
        require "prism"
        puts JSON::VERSION
        puts Prism::VERSION
        $LOADED_FEATURES.each { |f| puts f if f.match?(/json|prism/) }
      EOS
      out, err, status = Open3.capture3(*b.ruby_command, "-e", script, unsetenv_others: true)
      assert status.success?, "bundle Ruby failed: #{err}"
      lines = out.lines.map(&:chomp)
      assert_equal GEMS["json"], lines[0]
      assert_equal GEMS["prism"], lines[1]
      features = lines[2..]
      refute_empty features
      assert features.all? { |f| f.start_with?(b.path) },
             "every json/prism feature must load from inside the bundle: #{features}"
    end

    # Criterion 2: the same command without the -I flags loads the
    # standard library's versions instead (the skew the bundle removes).
    def test_without_the_bundle_flags_the_standard_library_versions_load
      b = self.class.bundle
      script = <<~'EOS'
        require "json"
        require "prism"
        puts JSON::VERSION
        puts Prism::VERSION
      EOS
      out, err, status =
        Open3.capture3(b.ruby_command[0], "--disable-gems", "-e", script, unsetenv_others: true)
      assert status.success?, "bundle Ruby failed: #{err}"
      lines = out.lines.map(&:chomp)
      assert_equal [STDLIB_VERSIONS["json"], STDLIB_VERSIONS["prism"]], lines
    end

    # Criterion 3: building again with the same inputs (the gems hash in
    # another order) returns the same path and digest and leaves exactly
    # one bundle directory and no staging directory in the store.
    def test_rebuild_with_same_inputs_returns_the_same_bundle
      b = self.class.bundle
      store = self.class.store
      again = Rax::EpochBundle.build(
        ruby_prefix: self.class.prefix,
        gems: { "prism" => "1.9.0", "json" => "2.21.2" },
        store: store
      )
      assert_equal b.path, again.path
      assert_equal b.digest, again.digest
      assert_equal [b.path], Dir.glob(File.join(store, "bundles", "*"))
      assert_equal [], Dir.glob(File.join(store, "bundles", ".staging-*"))
    end

    # Criterion 4: a missing gem version raises Error and leaves no
    # staging directory (guarantee G3). The failure is detected before any
    # staging directory is created, so the store is left empty.
    def test_missing_gem_raises_and_leaves_no_staging
      Dir.mktmpdir do |store|
        e = assert_raises(Rax::EpochBundle::Error) do
          Rax::EpochBundle.build(ruby_prefix: self.class.prefix,
                                 gems: { "json" => "9.9.9" }, store: store)
        end
        assert_includes e.message, "json-9.9.9"
        assert_equal [], Dir.children(store)
      end
    end

    # Guarantee G3: a build that fails after the staging directory exists
    # (here the staged Ruby's measurement gives unexpected output) leaves
    # no staging directory, even when the staged tree holds a
    # non-writable subdirectory copied from the prefix, which a plain
    # rm_rf would silently leave behind.
    def test_a_mid_build_failure_removes_the_staging_directory
      Dir.mktmpdir("rax-epoch-bundle-fake-prefix-") do |fake_prefix|
        FileUtils.mkdir_p(File.join(fake_prefix, "bin"))
        FileUtils.mkdir_p(File.join(fake_prefix, "lib", "ruby", "gems", "4.0.0", "gems", "json-2.21.2"))
        prism_dir = File.join(fake_prefix, "lib", "ruby", "gems", "4.0.0", "gems", "prism-1.9.0")
        FileUtils.mkdir_p(prism_dir)
        File.write(File.join(prism_dir, "README"), "vendored\n")
        File.chmod(0o555, prism_dir)
        fake_ruby = File.join(fake_prefix, "bin", "ruby")
        File.write(fake_ruby, "#!/bin/sh\nprintf bogus\n")
        File.chmod(0o755, fake_ruby)
        begin
          Dir.mktmpdir do |store|
            e = assert_raises(Rax::EpochBundle::Error) do
              Rax::EpochBundle.build(ruby_prefix: fake_prefix, gems: GEMS, store: store)
            end
            assert_includes e.message, "unexpected output"
            assert_equal ["bundles"], Dir.children(store)
            assert_equal [], Dir.children(File.join(store, "bundles"))
          end
        ensure
          File.chmod(0o755, prism_dir)
        end
      end
    end

    # Criterion 5: open succeeds on the built bundle; after changing one
    # file (made writable first, restored in ensure), open raises Error
    # (guarantee G1). The restore in ensure keeps this test order-independent:
    # a corrupted bundle would break every test that opens the shared one.
    def test_open_succeeds_then_refuses_changed_content
      b = self.class.bundle
      assert_same_bundle b, Rax::EpochBundle.open(b.path)

      file = File.join(b.path, "bundle.json")
      original = File.binread(file)
      File.chmod(0o644, file)
      begin
        File.binwrite(file, original + " ")
        assert_raises(Rax::EpochBundle::Error) { Rax::EpochBundle.open(b.path) }
      ensure
        File.binwrite(file, original)
        File.chmod(0o444, file)
      end
      assert_same_bundle b, Rax::EpochBundle.open(b.path), "restored bytes open again"
    end

    # Criterion 6: opening an existing bundle file for writing or
    # appending raises Errno::EACCES (the build removed the write bits
    # from every regular file), unless the tests run as root, which
    # bypasses permission checks.
    def test_writing_into_the_bundle_fails
      b = self.class.bundle
      if Process.uid.zero?
        skip "running as root: the write bits cannot stop the write"
      end
      file = File.join(b.path, "bundle.json")
      assert_raises(Errno::EACCES) { File.open(file, "wb") }
      assert_raises(Errno::EACCES) do
        File.open(file, "ab") { |f| f.write("x") }
      end
    end

    # Criterion 7: a bundle built inside Dir.mktmpdir { } is removed by
    # the block's implicit cleanup (FileUtils.remove_entry, no force)
    # without any chmod: the build leaves every directory, including the
    # bundle root, owner-writable.
    def test_a_bundle_in_mktmpdir_is_removed_by_the_implicit_cleanup
      store = nil
      Dir.mktmpdir("rax-epoch-bundle-cleanup-") do |name|
        store = name
        Rax::EpochBundle.build(ruby_prefix: self.class.prefix, gems: GEMS, store: name)
      end
      refute File.exist?(store), "the implicit cleanup must delete the store without a chmod"
    end

    # G1: the directory name is the 64-hex part of the bundle digest.
    def test_directory_name_is_the_digest
      b = self.class.bundle
      assert_match(/\Asha256:[0-9a-f]{64}\z/, b.digest)
      assert_equal File.join(self.class.store, "bundles", b.digest.delete_prefix("sha256:")), b.path
    end

    def test_readers_match_the_spec
      b = self.class.bundle
      # The bundle's Ruby is a copy of the Ruby the tests run under, so its
      # measured RUBY_VERSION and RUBY_PLATFORM must match this process's.
      assert_equal RUBY_VERSION, b.ruby_version
      assert_equal RUBY_PLATFORM, b.platform
      assert_match(/\Asha256:[0-9a-f]{64}\z/, b.prefix_digest)
      assert_match(/\Asha256:[0-9a-f]{64}\z/, b.gems_lock_digest)
      assert_equal GEMS["prism"], b.prism_version
      assert_equal GEMS["json"], b.json_version
      assert_equal [
        File.join(b.path, "gems", "json-2.21.2", "lib"),
        File.join(b.path, "gems", "prism-1.9.0", "lib"),
      ], b.gem_lib_dirs
      assert_equal [
        File.join(b.path, "ruby", "bin", "ruby"),
        "--disable-gems",
        "-I", File.join(b.path, "gems", "json-2.21.2", "lib"),
        "-I", File.join(b.path, "gems", "prism-1.9.0", "lib"),
      ], b.ruby_command
    end

    def test_bundle_json_shape
      b = self.class.bundle
      doc = JSON.parse(File.read(File.join(b.path, "bundle.json")))
      assert_equal %w[gems ruby], doc.keys.sort
      assert_equal %w[platform prefix_digest version], doc["ruby"].keys.sort
      assert_equal b.ruby_version, doc["ruby"]["version"]
      assert_equal b.platform, doc["ruby"]["platform"]
      assert_equal b.prefix_digest, doc["ruby"]["prefix_digest"]
      assert_equal GEMS.keys.sort, doc["gems"].keys.sort
      GEMS.each do |name, version|
        assert_equal version, doc["gems"][name]["version"]
        assert_match(/\Asha256:[0-9a-f]{64}\z/, doc["gems"][name]["digest"])
      end
    end

    # Criterion 6 (second half) and step 4: the build removed the write
    # bits from every regular file in the bundle; the directories,
    # including the bundle root, keep their owner write bit, so a plain
    # recursive remove deletes the bundle without a chmod pass
    # (criterion 7). Pin both halves: no file carries a write bit, and the
    # bundle root stays owner-writable.
    def test_bundle_is_read_only_after_build
      b = self.class.bundle
      assert (File.lstat(b.path).mode & 0o200).nonzero?,
             "the bundle root must stay owner-writable so it can be deleted: #{b.path}"
      queue = [b.path]
      seen = 0
      while (current = queue.shift)
        Dir.children(current).each do |name|
          entry = File.join(current, name)
          stat = File.lstat(entry)
          next if stat.symlink?
          unless stat.directory?
            assert (stat.mode & 0o222).zero?, "no write bits allowed on bundle files: #{entry}"
            seen += 1
          end
          stat.directory? ? queue << entry : nil
        end
      end
      assert seen > 1000, "the bundle should contain the full Ruby copy"
    end

    def test_build_refuses_invalid_gem_names
      errors = [
        { "json/../../etc" => "2.21.2" },
        { "json" => "2.21.2 " },
        { "json" => "2.21.2;rm" },
        { "json" => 2_212 },
        { json: "2.21.2" },
        {},
      ]
      errors.each do |gems|
        Dir.mktmpdir do |store|
          assert_raises(ArgumentError) do
            Rax::EpochBundle.build(ruby_prefix: self.class.prefix, gems: gems, store: store)
          end
        end
      end
    end

    def test_build_refuses_a_missing_prefix
      Dir.mktmpdir do |store|
        e = assert_raises(Rax::EpochBundle::Error) do
          Rax::EpochBundle.build(ruby_prefix: "/nonexistent/rax-epoch-bundle-test",
                                 gems: GEMS, store: store)
        end
        assert_includes e.message, "/nonexistent/rax-epoch-bundle-test"
      end
    end

    private

    # EpochBundle is not a Data value; compare the readers the spec names.
    def assert_same_bundle(a, b, msg = nil)
      %i[path digest ruby_version platform prefix_digest gems_lock_digest
         prism_version json_version gem_lib_dirs ruby_command].each do |reader|
        assert_equal a.public_send(reader), b.public_send(reader),
                     "#{reader} of the reopened bundle differs#{msg ? " (#{msg})" : ""}"
      end
    end
  end
end
