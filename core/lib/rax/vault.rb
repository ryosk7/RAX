# frozen_string_literal: true

require "fileutils"
require "json"
require "rax/session_keys"

module Rax
  # $RAX_VAULT (design 7.1): per-session keys and journal anchors, apart
  # from the sessions so that whoever can rewrite a session directory still
  # cannot forge its MACs or roll its journal back unnoticed. Files are
  # 0600 in a 0700 directory, written by temp file, fsync and rename.
  class Vault
    MEMBERS = %i[payload idem digest handle journal blob seed].freeze

    def initialize(dir)
      @dir = dir
      %w[keys anchors].each { |sub| FileUtils.mkdir_p(File.join(dir, sub), mode: 0o700) }
      File.chmod(0o700, dir)
    end

    def create_keys(sid)
      path = keys_path(sid)
      raise ArgumentError, "keys for session #{sid} exist already" if File.exist?(path)

      keys = SessionKeys.generate
      tree = keys.to_h.to_h { |member, bytes| [member.to_s, bytes.unpack1("H*")] }
      Vault.write_file(path, JSON.generate(tree))
      keys
    end

    def keys(sid)
      tree = JSON.parse(File.read(keys_path(sid)))
      SessionKeys.new(**MEMBERS.to_h { |member| [member, [tree.fetch(member.to_s)].pack("H*").b] })
    end

    def anchor(sid)
      Anchor.new(File.join(@dir, "anchors", "#{Vault.check_sid(sid)}.json"))
    end

    # The (n, sum) of the last durable record of a journal.
    class Anchor
      def initialize(path)
        @path = path
      end

      def read
        return nil unless File.exist?(@path)

        tree = JSON.parse(File.read(@path))
        [tree.fetch("n"), tree.fetch("sum")]
      end

      def write(n, sum)
        Vault.write_file(@path, JSON.generate({ "n" => n, "sum" => sum }))
      end
    end

    def self.write_file(path, text)
      tmp = "#{path}.tmp"
      File.open(tmp, File::WRONLY | File::CREAT | File::TRUNC, 0o600) do |file|
        file.write(text)
        file.fsync
      end
      File.rename(tmp, path)
      File.open(File.dirname(path), File::RDONLY) { |dir| dir.fsync }
    end

    def self.check_sid(sid)
      raise ArgumentError, "a session id is 16 lower-case hex digits" unless sid.is_a?(String) && sid.match?(/\A[0-9a-f]{16}\z/)

      sid
    end

    private

    def keys_path(sid)
      File.join(@dir, "keys", "#{Vault.check_sid(sid)}.json")
    end
  end
end
