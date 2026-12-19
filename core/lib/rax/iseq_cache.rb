# frozen_string_literal: true

require "open3"
require "fileutils"

module Rax
  # The ISeq cache (design 6.1): the standard library files the driver loads at boot, compiled by the host into
  # $RAX_HOME/iseq/<version>-<platform>/. The guest reads it, never writes it, and loads an entry through
  # RubyVM::InstructionSequence.load_iseq when the file's path, size and mtime match the entry's name; the guest
  # computes the same name without hashing.
  module ISeqCache
    COMPLETE = "complete"

    module_function

    def dir(home, ruby) = File.join(home, "iseq", "#{ruby.version}-#{ruby.platform}")

    # Builds the cache once; returns its directory, or nil when it cannot be built (the guest then compiles).
    # guest_path maps a host path to the path the guest sees (Linux binds the install at /opt/ruby); entries are
    # named and compiled under that path, so __FILE__ and require_relative inside them work in the guest.
    def ensure(home, ruby, boot_libs:, guest_path:)
      target = dir(home, ruby)
      return target if File.exist?(File.join(target, COMPLETE))

      FileUtils.mkdir_p(target, mode: 0o700)
      features(ruby, boot_libs).each do |path|
        seen = guest_path.call(path)
        st = File.stat(path)
        file = File.join(target, "#{seen.tr('/', '%')}-#{st.size}-#{st.mtime.to_i}.bin")
        next if File.exist?(file)

        bytes = RubyVM::InstructionSequence.compile(File.read(path), seen, seen, 1).to_binary
        tmp = "#{file}.tmp-#{Process.pid}"
        File.binwrite(tmp, bytes)
        File.chmod(0o600, tmp)
        File.rename(tmp, file)
      end
      File.write(File.join(target, COMPLETE), "")
      target
    rescue SystemCallError, ScriptError, StandardError
      nil
    end

    # The Ruby files inside the Ruby install that requiring boot_libs loads, found in a fresh host process.
    def features(ruby, boot_libs)
      script = "#{boot_libs.inspect}.each { require _1 }; puts $LOADED_FEATURES"
      args = [ruby.ruby, "--disable-gems", *ruby.gem_paths.flat_map { ["-I", _1] }, "-e", script]
      out, status = Open3.capture2(*args)
      return [] unless status.success?

      out.lines.map(&:chomp).select { _1.end_with?(".rb") && _1.start_with?(ruby.prefix + "/") && File.file?(_1) }
    end
  end
end
