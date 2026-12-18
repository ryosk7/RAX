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
  # tests run under, into a temp store, and shared across the tests. Built
  # bundles are read-only, directories included, so every store is cleaned
  # through Rax::EpochBundle.remove.
  class EpochBundleTest < Minitest::Test
    PREFIX = File.expand_path(RbConfig::CONFIG["prefix"])
    GEMS = { "json" => "2.21.2", "prism" => "1.9.0" }.freeze
    # The versions the pinned Ruby's standard library loads with
    # --disable-gems (the skew the bundle removes, criterion 2): a future
    # change of the pinned Ruby shifts them and this assertion fails loudly.
    STDLIB_VERSIONS = { "json" => "2.18.3", "prism" => "1.8.2" }.freeze

    def self.bundle
      @bundle ||= build_shared
    end

    def self.store
      @store
    end

    def self.prefix
      PREFIX
    end

    # Delete the store when the process exits. Minitest has no per-class
    # after-all hook, so this uses Minitest.after_run, which the verify
    # entrypoint (all test files in one process) runs once at exit.
    def self.cleanup_store
      store, @store = @store, nil
      remove_store(store) if store
    end

    def self.build_shared
      @store = Dir.mktmpdir("rax-epoch-bundle-test-")
      @bundle = Rax::EpochBundle.build(ruby_prefix: PREFIX, gems: GEMS, store: @store)
    end

    # Remove every bundle of +store+ with EpochBundle.remove, then the store
    # (FileUtils.rm_r raises if anything is left).
    def self.remove_store(store)
      Dir.glob(File.join(store, "bundles", "*")).each { |bundle| Rax::EpochBundle.remove(bundle) }
      FileUtils.rm_r(store)
    end

    Minitest.after_run { cleanup_store }

    # Criterion 1: ruby_command + ["-e", ...], run with a cleared
    # environment, loads json 2.21.2 and prism 1.9.0, and every loaded
    # json/prism feature lies under the vendored gem's lib/ directory (not
    # the bundle's own copy of the standard library).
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
      vendored = GEMS.map { |name, version| File.join(b.path, "gems", "#{name}-#{version}", "lib") + "/" }
      assert features.all? { |f| vendored.any? { |dir| f.start_with?(dir) } },
             "every json/prism feature must load from a vendored gem's lib/: #{features}"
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

    # Criterion 6: nothing in a built bundle can be written, created or
    # deleted (the build removed the write bits of every file and
    # directory), unless the tests run as root, which bypasses permission
    # checks.
    def test_writing_into_the_bundle_fails
      b = self.class.bundle
      skip "running as root: the write bits cannot stop the write" if Process.uid.zero?
      file = File.join(b.path, "bundle.json")
      assert_raises(Errno::EACCES) { File.open(file, "wb") }
      assert_raises(Errno::EACCES) { File.open(file, "ab") { |f| f.write("x") } }
      assert_raises(Errno::EACCES) { File.write(File.join(b.path, "new_file"), "x") }
      assert_raises(Errno::EACCES) { File.write(File.join(b.path, "gems", "new_file"), "x") }
      assert_raises(Errno::EACCES) { File.unlink(file) }
      assert_raises(Errno::EACCES) { Dir.mkdir(File.join(b.path, "ruby", "new_dir")) }
    end

    # remove deletes a built bundle, read-only directories included.
    def test_remove_deletes_a_bundle
      Dir.mktmpdir("rax-epoch-bundle-remove-") do |store|
        built = Rax::EpochBundle.build(ruby_prefix: self.class.prefix, gems: { "json" => "2.21.2" }, store: store)
        assert File.exist?(built.path)
        assert_nil Rax::EpochBundle.remove(built.path)
        refute File.exist?(built.path)
        assert_equal [], Dir.children(File.join(store, "bundles"))
      end
    end

    # remove refuses anything that is not a bundles/<64 hex> directory, and
    # never follows a symlink.
    def test_remove_refuses_anything_but_a_bundle_directory
      Dir.mktmpdir("rax-epoch-bundle-refuse-") do |dir|
        not_bundles = File.join(dir, "other", "a" * 64)
        bad_name = File.join(dir, "bundles", "not-a-digest")
        short = File.join(dir, "bundles", "a" * 63)
        target = File.join(dir, "target")
        [not_bundles, bad_name, short, target].each { |d| FileUtils.mkdir_p(d) }
        link = File.join(dir, "bundles", "b" * 64)
        File.symlink(target, link)
        [not_bundles, bad_name, short, link, dir].each do |path|
          assert_raises(Rax::EpochBundle::Error, "remove must refuse #{path}") { Rax::EpochBundle.remove(path) }
          assert File.exist?(path), "a refused remove must not delete #{path}"
        end
        assert File.directory?(target), "remove must not follow a symlink"
      end
    end

    # open expands a relative path: path, gem_lib_dirs and ruby_command are
    # absolute and keep working from another directory.
    def test_open_with_a_relative_path_gives_absolute_paths
      b = self.class.bundle
      relative = File.join("bundles", File.basename(b.path))
      reopened = Dir.chdir(self.class.store) { Rax::EpochBundle.open(relative) }
      assert_equal b.path, reopened.path
      assert reopened.ruby_command.first.start_with?("/")
      assert reopened.gem_lib_dirs.all? { |dir| dir.start_with?("/") }
      out, _err, status = Open3.capture3(*reopened.ruby_command, "-e", "print 1", unsetenv_others: true)
      assert status.success?
      assert_equal "1", out
    end

    def test_open_does_not_freeze_the_callers_string
      b = self.class.bundle
      path = +b.path
      reopened = Rax::EpochBundle.open(path)
      refute path.frozen?, "open must not freeze the caller's String in place"
      assert reopened.path.frozen?
      assert reopened.prism_version.frozen?
      assert reopened.json_version.frozen?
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

    # Step 4: no regular file and no directory of the bundle, the root
    # included, carries a write bit after the build.
    def test_bundle_is_read_only_after_build
      b = self.class.bundle
      files = 0
      dirs = 0
      queue = [b.path]
      while (current = queue.shift)
        stat = File.lstat(current)
        next if stat.symlink?
        assert (stat.mode & 0o222).zero?, "no write bits allowed in a bundle: #{current}"
        if stat.directory?
          dirs += 1
          Dir.children(current).each { |name| queue << File.join(current, name) }
        else
          files += 1
        end
      end
      assert files > 1000, "the bundle should contain the full Ruby copy"
      assert dirs > 100, "the bundle should contain the Ruby copy's directories"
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
