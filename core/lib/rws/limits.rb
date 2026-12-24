# frozen_string_literal: true

module RWS
  # The limits for a guest and its turns. Disk and open files have no limit of rws's own: those are the operating
  # system's.
  class Limits < Data.define(
    :soft_ms,            # soft wall clock per turn: the driver raises RWS::TurnTimeout
    :hard_extra_ms,      # the host kills the guest this long after the soft deadline
    :memory_bytes,       # bytes one turn may allocate in all, garbage included (the box's allocation budget)
    :output_bytes,       # output kept per turn and stream; the rest is counted
    :snapshot_bytes,     # a snapshot; names past it are losses
    :value_chars,        # characters of a rendered value in the observation
    :output_chars,       # characters of output in the observation
    :boot_ms             # how long a guest may take to boot and restore
  )
    MiB = 1024 * 1024

    DEFAULTS = {
      soft_ms: 60_000, hard_extra_ms: 10_000, memory_bytes: 8192 * MiB, output_bytes: 16 * MiB, snapshot_bytes: 512 * MiB,
      value_chars: 2000, output_chars: 8000, boot_ms: 30_000
    }.freeze

    def self.default = new(**DEFAULTS)

    def hard_ms = soft_ms + hard_extra_ms
  end
end
