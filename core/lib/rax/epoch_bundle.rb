# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "rax/canonical_json"
require "rax/tree_digest"

module Rax
  # The epoch bundle (design §7.9 and glossary "epoch bundle"; review
  # finding RA C1): a copy of the pinned Ruby install plus vendored copies of
  # the gems the epoch chose, named by the tree digest of its full content.
  # The guest and the helper run it as `ruby --disable-gems -I <bundle gem
  # lib> …` (ruby_command), so nothing outside the bundle decides what loads:
  # the host's gem directory and the core's environment are both out.
  #
  # Layout of <store>/bundles/<64 hex digits of the digest>/:
  #
  #   ruby/                    full copy of the pinned Ruby prefix
  #   gems/<name>-<version>/   copy of each chosen gem
  #   bundle.json              Rax::CanonicalJSON of
  #     {"ruby":{"version","platform","prefix_digest"},
  #      "gems":{name:{"version","digest"}}}
  #
  # prefix_digest is the tree digest of ruby/; each gem's digest is the tree
  # digest of its staged copy. gems_lock_digest is "sha256:" + SHA256 of the
  # canonical JSON of the "gems" member. bundle.json holds no measured gem
  # versions: a bundle without prism or json is legal, and the version of a
  # vendored gem is its directory's version, which build asserts the staged
  # Ruby actually loads (see measure_and_check_gem_versions).
  #
  # build copies, never links: a later change of the source install cannot
  # alter a built bundle. After the atomic rename the write bits are removed
  # from every regular file and every directory, the bundle root included
  # (never through a symlink), so creating, changing, renaming or deleting
  # anything inside a built bundle fails with Errno::EACCES for a non-root
  # user. Deleting a bundle is deliberate: EpochBundle.remove. Tampering that
  # gets past the modes is still caught by open's digest check.
  class EpochBundle
    class Error < StandardError; end

    # Gem names and versions become path components of the bundle and of the
    # gem directory lookup; anything else is rejected before any I/O.
    GEM_COMPONENT = /\A[a-z0-9_.-]+\z/i

    DIGEST = /\Asha256:[0-9a-f]{64}\z/

    attr_reader :path, :digest, :ruby_version, :platform, :prefix_digest,
                :gems_lock_digest, :prism_version, :json_version, :gem_lib_dirs

    # Assemble the bundle for +ruby_prefix+ (an installed Ruby with
    # bin/ruby) and +gems+ (a Hash of gem name => exact version, one or
    # more) into <store>/bundles/, and return the built bundle. The staging
    # directory is removed on any error; a build whose content was built
    # before returns the existing bundle after open has verified it.
    def self.build(ruby_prefix:, gems:, store:)
      check_gems_input(gems)
      sorted = gems.sort.to_h
      check_prefix(ruby_prefix)
      source_gems_dir = File.join(ruby_prefix, "lib", "ruby", "gems", find_abi(ruby_prefix), "gems")
      check_gems_present(source_gems_dir, sorted)

      bundles_dir = File.join(store, "bundles")
      begin
        FileUtils.mkdir_p(bundles_dir)
      rescue SystemCallError => e
        raise Error, "EpochBundle: cannot create #{bundles_dir.inspect}: #{e.message}"
      end

      staging = free_staging_dir(bundles_dir)
      begin
        FileUtils.mkdir_p(staging)
        FileUtils.cp_r(ruby_prefix, File.join(staging, "ruby"), preserve: true)
        FileUtils.mkdir_p(File.join(staging, "gems"))
        sorted.each do |name, version|
          FileUtils.cp_r(File.join(source_gems_dir, "#{name}-#{version}"),
                         File.join(staging, "gems", "#{name}-#{version}"), preserve: true)
        end

        ruby_version, platform = measure_ruby(File.join(staging, "ruby", "bin", "ruby"))
        prefix_digest = Rax::TreeDigest.of(File.join(staging, "ruby"))
        gems_doc = {}
        sorted.each do |name, version|
          gems_doc[name] = { "version" => version, "digest" => Rax::TreeDigest.of(gem_dir(staging, name, version)) }
        end
        prism_version, json_version = measure_and_check_gem_versions(staging, sorted)
        write_bundle_json(staging, ruby_version, platform, prefix_digest, gems_doc)

        digest = Rax::TreeDigest.of(staging)
        final = File.join(bundles_dir, digest.delete_prefix("sha256:"))
        if File.exist?(final)
          # Same content built before: the rename would be a no-op anyway.
          return open(final)
        end
        begin
          File.rename(staging, final)
        rescue Errno::EEXIST, Errno::ENOTEMPTY
          # A concurrent builder won the rename (one builder is assumed; the
          # rename keeps the store consistent regardless).
          return open(final)
        end
        make_read_only(final)
        new(path: final, digest: digest, ruby_version: ruby_version, platform: platform,
            prefix_digest: prefix_digest,
            gems_lock_digest: gems_lock_digest(gems_doc),
            prism_version: prism_version, json_version: json_version, gems: sorted)
      ensure
        remove_staging(staging, $!) if File.exist?(staging)
      end
    end

    # Delete the built bundle at +path+: restore the owner write bit on its
    # directories (top-down, never through a symlink), then remove it. Only a
    # directory named by a 64-hex digest directly inside a "bundles"
    # directory is accepted, so this cannot be pointed at an arbitrary tree.
    def self.remove(path)
      full = File.expand_path(path)
      unless File.basename(full).match?(/\A[0-9a-f]{64}\z/) && File.basename(File.dirname(full)) == "bundles"
        raise Error, "EpochBundle.remove: #{path.inspect} is not a bundles/<64 hex digest> directory"
      end
      unless File.lstat(full).directory?
        raise Error, "EpochBundle.remove: #{path.inspect} is not a directory (symlinks are refused)"
      end
      make_dirs_writable(full)
      FileUtils.rm_r(full)
      nil
    end

    # Reopen the bundle at +path+, verifying its directory name is the tree
    # digest of its current content; anything else is Error. The readers
    # then come from bundle.json (bytes covered by that digest), with
    # prism_version/json_version derived from the vendored gems' versions,
    # and gems_lock_digest recomputed from the "gems" member.
    def self.open(path)
      path = File.expand_path(path)
      unless File.directory?(path)
        raise Error, "EpochBundle: #{path.inspect} is not a directory"
      end
      digest = Rax::TreeDigest.of(path)
      name = File.basename(path)
      unless digest == "sha256:#{name}"
        raise Error, "EpochBundle: #{path.inspect} content digest #{digest} does not match directory name #{name.inspect}"
      end
      doc = read_bundle_doc(path)
      gems = doc["gems"]
      gem_versions = gems.to_h { |name, entry| [name, entry["version"]] }
      ruby_version = doc["ruby"]["version"]
      platform = doc["ruby"]["platform"]
      prefix_digest = doc["ruby"]["prefix_digest"]
      new(path: path, digest: digest, ruby_version: ruby_version, platform: platform,
          prefix_digest: prefix_digest, gems_lock_digest: gems_lock_digest(gems),
          prism_version: gem_versions["prism"],
          json_version: gem_versions["json"], gems: gem_versions)
    end

    # [<path>/ruby/bin/ruby, "--disable-gems", "-I", <gem lib dir>, …] with
    # the gems sorted by name. The gem lib dirs hold the compiled
    # extensions (lib/json/ext/*.so, lib/prism/prism.so).
    def ruby_command
      cmd = [File.join(@path, "ruby", "bin", "ruby"), "--disable-gems"]
      @gem_lib_dirs.each { |dir| cmd += ["-I", dir] }
      cmd.map(&:freeze).freeze
    end

    def self.check_gems_input(gems)
      unless gems.is_a?(Hash)
        raise ArgumentError, "EpochBundle gems: must be a Hash of gem name to exact version"
      end
      if gems.empty?
        raise ArgumentError, "EpochBundle gems: at least one gem is required"
      end
      gems.each do |name, version|
        unless name.is_a?(String) && GEM_COMPONENT.match?(name)
          raise ArgumentError,
                "EpochBundle gem name #{name.inspect} must match #{GEM_COMPONENT} (it becomes a path component)"
        end
        unless version.is_a?(String) && GEM_COMPONENT.match?(version)
          raise ArgumentError,
                "EpochBundle gem #{name.inspect} version #{version.inspect} must match #{GEM_COMPONENT} (it becomes a path component)"
        end
      end
    end

    def self.check_prefix(ruby_prefix)
      unless File.directory?(ruby_prefix)
        raise Error, "EpochBundle: ruby prefix #{ruby_prefix.inspect} is not a directory"
      end
      unless File.file?(File.join(ruby_prefix, "bin", "ruby"))
        raise Error, "EpochBundle: ruby prefix #{ruby_prefix.inspect} has no bin/ruby"
      end
    end

    # The gem ABI directory under lib/ruby/gems/; the spec says there is one.
    def self.find_abi(ruby_prefix)
      base = File.join(ruby_prefix, "lib", "ruby", "gems")
      unless File.directory?(base)
        raise Error, "EpochBundle: ruby prefix #{ruby_prefix.inspect} has no #{File.join("lib", "ruby", "gems")} directory"
      end
      abis = Dir.children(base).select { |name| File.directory?(File.join(base, name)) }
      unless abis.length == 1
        raise Error, "EpochBundle: expected one gem ABI directory in #{base.inspect}, found #{abis.inspect}"
      end
      abis.first
    end

    def self.check_gems_present(source_gems_dir, sorted)
      sorted.each do |name, version|
        unless File.directory?(File.join(source_gems_dir, "#{name}-#{version}"))
          raise Error, "EpochBundle: gem #{name}-#{version} not found in #{source_gems_dir.inspect}"
        end
      end
    end

    def self.free_staging_dir(bundles_dir)
      n = 0
      loop do
        n += 1
        candidate = File.join(bundles_dir, ".staging-#{Process.pid}-#{n}")
        return candidate unless File.exist?(candidate)
      end
    end

    def self.gem_dir(bundle_root, name, version)
      File.join(bundle_root, "gems", "#{name}-#{version}")
    end

    # Measure RUBY_VERSION and RUBY_PLATFORM by running the staged Ruby
    # itself with a cleared environment, never from the core's Ruby.
    def self.measure_ruby(staged_ruby)
      lines = run(staged_ruby, ["--disable-gems"], "puts RUBY_VERSION; puts RUBY_PLATFORM")
      unless lines.length == 2 && lines.all? { |line| line.match?(/\A[^\s]+\z/) }
        raise Error, "EpochBundle: staged Ruby gave unexpected output #{lines.inspect}"
      end
      lines
    end

    # Run the staged Ruby through the bundle command and read the versions
    # of the requested prism and json gems. The measured version must equal
    # the requested version: the vendored copy is what the epoch pins, and a
    # mismatch (for example a gem whose files load as another version) means
    # the bundle would not do what its name says. G2.
    def self.measure_and_check_gem_versions(staging, sorted)
      requested = %w[prism json].select { |name| sorted.key?(name) }
      measured = {}
      unless requested.empty?
        script = requested.map do |name|
          constant = name == "prism" ? "Prism::VERSION" : "JSON::VERSION"
          %(require "#{name}"; puts #{constant})
        end.join("; ")
        args = ["--disable-gems"]
        sorted.each_key { |name| args += ["-I", gem_dir(staging, name, sorted[name]) + "/lib"] }
        lines = run(File.join(staging, "ruby", "bin", "ruby"), args, script)
        unless lines.length == requested.length && lines.all? { |line| line.match?(/\A[^\s]+\z/) }
          raise Error, "EpochBundle: gem version measurement gave unexpected output #{lines.inspect}"
        end
        requested.zip(lines) { |name, line| measured[name] = line }
      end
      prism =
        if sorted.key?("prism")
          check_measured(measured["prism"], "prism", sorted["prism"])
        else
          nil # allowed only because the gem was not requested
        end
      json =
        if sorted.key?("json")
          check_measured(measured["json"], "json", sorted["json"])
        else
          nil # allowed only because the gem was not requested
        end
      [prism, json]
    end

    def self.check_measured(measured, name, requested)
      unless measured == requested
        raise Error, "EpochBundle: vendored #{name} loads as #{measured.inspect}, requested #{requested.inspect}"
      end
      measured
    end

    def self.gems_lock_digest(gems)
      ("sha256:" + Digest::SHA256.hexdigest(Rax::CanonicalJSON.generate(gems))).freeze
    end

    def self.write_bundle_json(staging, ruby_version, platform, prefix_digest, gems_doc)
      doc = {
        "ruby" => {
          "version" => ruby_version,
          "platform" => platform,
          "prefix_digest" => prefix_digest,
        },
        "gems" => gems_doc,
      }
      target = File.join(staging, "bundle.json")
      tmp = "#{target}.tmp"
      File.open(tmp, "wb") { |file| file.write(Rax::CanonicalJSON.generate(doc)) }
      File.rename(tmp, target)
    end

    def self.read_bundle_doc(path)
      file = File.join(path, "bundle.json")
      unless File.file?(file)
        raise Error, "EpochBundle: #{path.inspect} has no bundle.json"
      end
      doc =
        begin
          JSON.parse(File.read(file))
        rescue JSON::ParserError => e
          raise Error, "EpochBundle: #{path.inspect} bundle.json is not a JSON object: #{e.message}"
        end
      unless doc.is_a?(Hash) && doc["ruby"].is_a?(Hash) && doc["gems"].is_a?(Hash)
        raise Error, "EpochBundle: #{path.inspect} bundle.json does not hold the ruby and gems objects"
      end
      %w[version platform].each do |key|
        check_string(doc["ruby"][key], "bundle.json ruby.#{key}", path)
      end
      check_digest(doc["ruby"]["prefix_digest"], "bundle.json ruby.prefix_digest", path)
      doc["gems"].each do |name, entry|
        unless name.is_a?(String) && GEM_COMPONENT.match?(name)
          raise Error,
                "EpochBundle: #{path.inspect} bundle.json gem name #{name.inspect} " \
                "must match #{GEM_COMPONENT} (it becomes a path component)"
        end
        unless entry.is_a?(Hash)
          raise Error, "EpochBundle: #{path.inspect} bundle.json gems[#{name.inspect}] is not an object"
        end
        version = entry["version"]
        unless version.is_a?(String) && GEM_COMPONENT.match?(version)
          raise Error,
                "EpochBundle: #{path.inspect} bundle.json gems[#{name.inspect}].version " \
                "#{version.inspect} must match #{GEM_COMPONENT} (it becomes a path component)"
        end
        check_digest(entry["digest"], "bundle.json gems[#{name.inspect}].digest", path)
      end
      doc
    end

    def self.check_string(value, where, path)
      unless value.is_a?(String) && !value.empty?
        raise Error, "EpochBundle: #{path.inspect} #{where} is not a non-empty String"
      end
    end

    def self.check_digest(value, where, path)
      unless value.is_a?(String) && DIGEST.match?(value)
        raise Error, "EpochBundle: #{path.inspect} #{where} is not a sha256 digest"
      end
    end

    # Remove the write bits from every regular file and directory of the
    # bundle, the root included. Symlinks are skipped: chmod follows them on
    # Linux. Removing a directory's write bit does not stop chmod of its
    # entries (that needs ownership only), so the order does not matter.
    def self.make_read_only(dir)
      each_entry(dir) do |entry, stat|
        File.chmod(stat.mode & ~0o222, entry) unless stat.symlink?
      end
    end

    # Restore the owner write bit of +dir+ and every directory below it,
    # top-down, so a recursive remove can unlink their entries. Symlinks are
    # never followed or chmodded.
    def self.make_dirs_writable(dir)
      each_entry(dir) do |entry, stat|
        File.chmod(stat.mode | 0o200, entry) if stat.directory?
      end
    end

    # +dir+ and every entry below it, breadth first (a directory before its
    # entries), with its lstat; symlinks are yielded, never followed.
    def self.each_entry(dir)
      queue = [dir]
      while (current = queue.shift)
        stat = File.lstat(current)
        yield current, stat
        next unless stat.directory?
        Dir.children(current).each { |name| queue << File.join(current, name) }
      end
    end

    # Remove a staging directory after a finished or failed build. A copied
    # prefix may hold read-only directories, so their owner write bits come
    # back first. A staging directory that cannot be removed raises (a failed
    # build must leave no partial bundle) and names the error that ended the
    # build, if any.
    def self.remove_staging(staging, cause)
      make_dirs_writable(staging)
      FileUtils.rm_r(staging)
    rescue SystemCallError => e
      after = cause ? " (the build had failed: #{cause.class}: #{cause.message})" : ""
      raise Error, "EpochBundle: could not remove staging #{staging.inspect}: #{e.message}#{after}"
    end

    # Run a script under the bundle's Ruby with a cleared environment
    # (spec "Must not": unsetenv_others and nothing else at all).
    def self.run(ruby, args, script)
      out, err, status = Open3.capture3(ruby, *args, "-e", script, unsetenv_others: true)
      unless status.success?
        raise Error, "EpochBundle: bundle Ruby failed (exit #{status.exitstatus}): #{err.strip}"
      end
      out.lines.map(&:chomp)
    end

    private_class_method :check_gems_input, :check_prefix, :find_abi, :check_gems_present,
                         :free_staging_dir, :gem_dir, :measure_ruby,
                         :measure_and_check_gem_versions, :check_measured,
                         :write_bundle_json, :gems_lock_digest, :read_bundle_doc,
                         :check_string, :check_digest, :make_read_only,
                         :make_dirs_writable, :each_entry, :remove_staging, :run

    private

    # +gems+ is the bundle's gem name to exact version mapping, in the
    # order the bundle was built (build passes its sorted input; open
    # passes the digest-verified bundle.json member, whose CanonicalJSON
    # order is by name). gem_lib_dirs and ruby_command are "in gems: order
    # sorted by name", which for the name-version directory layout is not
    # the same order as sorting the directory names.
    def initialize(path:, digest:, ruby_version:, platform:, prefix_digest:,
                   gems_lock_digest:, prism_version:, json_version:, gems:)
      @path = path.dup.freeze
      @digest = digest.freeze
      @ruby_version = ruby_version.freeze
      @platform = platform.freeze
      @prefix_digest = prefix_digest.freeze
      @gems_lock_digest = gems_lock_digest.freeze
      @prism_version = prism_version&.dup&.freeze
      @json_version = json_version&.dup&.freeze
      @gem_lib_dirs = gems.sort.map do |name, version|
        File.join(@path, "gems", "#{name}-#{version}", "lib").freeze
      end.freeze
      freeze
    end
  end
end
