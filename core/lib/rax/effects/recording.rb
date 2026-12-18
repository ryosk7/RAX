# frozen_string_literal: true

require "json"

module Rax
  module Effects
    # The effect results of one turn attempt as the journal recorded them,
    # for replay (design 4.3 step 3, 7.6). Built from effect_result records;
    # a recorded result is returned only after the live request's
    # payload_mac equals the recorded one.
    class Recording
      Entry = Data.define(:payload_mac, :status, :value, :error)

      # records: the journal's records (Journal#records); blobs: its
      # BlobStore. Only effect_result records of turn/attempt are used.
      def self.from_journal(records, blobs, turn:, attempt:)
        entries = {}
        records.each do |record|
          next unless record["t"] == "effect_result" && record["turn"] == turn && record["attempt"] == attempt

          value = record["value_ref"] && Value.decode(JSON.parse(blobs.get(record["value_ref"])))
          error = record["error_ref"] && blobs.get(record["error_ref"]).force_encoding(Encoding::UTF_8)
          entries[record["seq"]] = Entry.new(payload_mac: record["payload_mac"], status: record["status"].to_sym,
                                             value: value, error: error)
        end
        new(turn: turn, attempt: attempt, entries: entries)
      end

      def initialize(turn:, attempt:, entries:)
        @turn = turn
        @attempt = attempt
        @entries = entries.freeze
        @allow_fewer = false
      end

      # For a turn a time budget stopped: the replay may stop earlier, so it
      # may perform fewer of the recorded effects (each one it performs is
      # still checked).
      def allow_fewer!
        @allow_fewer = true
        self
      end

      # The recorded result at seq, or Divergence naming turn, seq and the
      # field that differs (never a value).
      def result(turn:, attempt:, seq:, effect:, payload_mac:)
        check_turn(turn, attempt)
        entry = @entries[seq]
        where = "turn #{turn} attempt #{attempt} seq #{seq} (#{effect.target}.#{effect.method})"
        raise Divergence, "#{where}: the journal has no effect here" unless entry
        raise Divergence, "#{where}: payload_mac differs from the journal" unless entry.payload_mac == payload_mac

        case entry.status
        when :ok
          EffectResult.new(status: :ok, value: Value.decode(Value.encode(entry.value)), error: nil, source: :journal)
        when :denied, :error
          EffectResult.new(status: entry.status, value: nil, error: entry.error, source: :journal)
        else
          raise Divergence, "#{where}: the journal's outcome is #{entry.status}, which a committed turn cannot have"
        end
      end

      # Called when the task ends: every recorded effect must have been
      # performed.
      def finish!(turn:, attempt:, performed:)
        check_turn(turn, attempt)
        missing = @entries.keys.count { |seq| seq > performed }
        return if missing.zero? || @allow_fewer

        raise Divergence, "turn #{turn} attempt #{attempt}: the journal has #{missing} more effect(s) than the replay performed"
      end

      private

      def check_turn(turn, attempt)
        return if turn == @turn && attempt == @attempt

        raise ArgumentError, "this recording is of turn #{@turn} attempt #{@attempt}"
      end
    end
  end
end
