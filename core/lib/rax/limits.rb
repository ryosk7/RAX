# frozen_string_literal: true

require "json"

module Rax
  # The person's limits for a guest and its turns (design 7.3). The defaults
  # are first values; $RAX_HOME/config.json may override any of them by name.
  class Limits < Data.define(
    :soft_ms,            # soft wall clock per turn: the driver raises Rax::TurnTimeout
    :hard_extra_ms,      # the host kills the guest this long after the soft deadline
    :memory_bytes,       # guest memory (Linux: MemoryMax; macOS: the footprint watchdog)
    :scratch_bytes,      # scratch in all (the host's poll)
    :scratch_file_bytes, # one file in scratch (RLIMIT_FSIZE)
    :nofile,             # open files (RLIMIT_NOFILE)
    :tasks,              # Linux: TasksMax
    :output_bytes,       # output kept per turn and stream; the rest is counted
    :snapshot_bytes,     # a snapshot; names past it are losses
    :value_chars,        # characters of a rendered value in the observation
    :output_chars,       # characters of output in the observation
    :boot_ms             # how long a guest may take to boot and restore
  )
    MiB = 1024 * 1024

    DEFAULTS = {
      soft_ms: 60_000, hard_extra_ms: 10_000, memory_bytes: 2048 * MiB, scratch_bytes: 1024 * MiB,
      scratch_file_bytes: 256 * MiB, nofile: 256, tasks: 256, output_bytes: 16 * MiB, snapshot_bytes: 512 * MiB,
      value_chars: 2000, output_chars: 8000, boot_ms: 30_000
    }.freeze

    def self.default = new(**DEFAULTS)

    # The defaults overridden by the config file's members. An unknown name or
    # a value that is not a positive integer is an error, never ignored.
    def self.load(path)
      return default unless File.exist?(path)

      raw = JSON.parse(File.read(path))
      raise ArgumentError, "#{path}: expected a JSON object" unless raw.is_a?(Hash)

      overrides = raw.to_h do |name, value|
        key = name.to_sym
        raise ArgumentError, "#{path}: unknown limit #{name}" unless DEFAULTS.key?(key)
        raise ArgumentError, "#{path}: #{name} must be a positive integer" unless value.is_a?(Integer) && value.positive?

        [key, value]
      end
      new(**DEFAULTS, **overrides)
    end

    def hard_ms = soft_ms + hard_extra_ms
  end
end
