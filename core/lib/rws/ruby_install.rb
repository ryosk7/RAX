# frozen_string_literal: true

require "rbconfig"

module RWS
  # The CRuby the guest runs: the host's own Ruby, ruby master with the box patches (D-0030), its install prefix, and the load paths of
  # the bundled gems the guest gets on -I without RubyGems (design 6.1). Every path is a real path on the host.
  class RubyInstall < Data.define(:ruby, :prefix, :version, :platform, :gem_paths)
    # Bundled gems scripts commonly require. Fiddle is left out: it makes native calls.
    BUNDLED = %w[csv bigdecimal base64 rexml matrix prime ostruct benchmark logger].freeze

    def self.current
      prefix = File.realpath(RbConfig::CONFIG.fetch("prefix"))
      ruby = File.realpath(RbConfig.ruby)
      raise ArgumentError, "#{ruby} is not inside its prefix #{prefix}" unless ruby.start_with?(prefix + "/")

      new(ruby: ruby, prefix: prefix, version: RUBY_VERSION, platform: RUBY_PLATFORM, gem_paths: bundled_paths)
    end

    # For each bundled gem, the lib directory of its newest installed version and, for a native gem, its
    # extension directory.
    def self.bundled_paths
      api = RbConfig::CONFIG.fetch("ruby_version")
      gems = File.join(RbConfig::CONFIG.fetch("rubylibprefix"), "gems", api)
      BUNDLED.flat_map do |name|
        dirs = Dir.glob(File.join(gems, "gems", "#{name}-[0-9]*")).select { File.directory?(File.join(_1, "lib")) }
        newest = dirs.max_by { File.basename(_1).delete_prefix("#{name}-").split(".").map(&:to_i) }
        next [] unless newest

        ext = Dir.glob(File.join(gems, "extensions", "*", "#{api}*", File.basename(newest))).first
        [File.join(newest, "lib"), ext].compact.map { File.realpath(_1) }
      end
    end
  end
end
