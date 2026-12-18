# frozen_string_literal: true

require "rax/observation"
require "rax/script"

module Rax
  # Recovery steps of design 7.5 over a session's records. The loop calls
  # them (Rax::Loop.recover); they write only to the journal.
  module Recovery
    TURN_ENDS = %w[turn_commit abort].freeze

    # [turn, attempt] of a turn that began and was neither committed nor
    # aborted, or nil.
    def self.open_turn(records)
      begin_record = records.reverse.find { |r| r["t"] == "turn_begin" }
      return nil unless begin_record

      key = begin_record.values_at("turn", "attempt")
      closed = records.any? { |r| TURN_ENDS.include?(r["t"]) && r.values_at("turn", "attempt") == key }
      closed ? nil : key
    end

    # Aborts an open turn. Every outward effect with an intent and no result
    # may or may not have happened: it becomes needs_attention.
    def self.interrupt_open_turn!(journal, records)
      turn, attempt = open_turn(records)
      return unless turn

      mine = records.select { |r| r["turn"] == turn && r["attempt"] == attempt }
      settled = mine.select { |r| %w[effect_result needs_attention].include?(r["t"]) }.map { |r| r["seq"] }
      mine.each do |intent|
        next unless intent["t"] == "effect_intent" && intent["class"] == "outward" && !settled.include?(intent["seq"])

        journal.append_durable(:needs_attention, turn: turn, attempt: attempt, seq: intent["seq"],
                                                 payload_mac: intent["payload_mac"], idem_key: intent["idem_key"])
      end
      journal.append_durable(:abort, turn: turn, attempt: attempt, reason: "interrupted")
    end

    # needs_attention records without a resolution.
    def self.unresolved(records)
      resolved = records.select { |r| r["t"] == "resolution" }.map { |r| r.values_at("turn", "seq") }
      records.select { |r| r["t"] == "needs_attention" && !resolved.include?(r.values_at("turn", "seq")) }
    end

    # The observation of every closed turn (committed or aborted) that has
    # none, as the live loop would have rendered it: an interrupted turn's
    # tells what had already happened, so the model does not repeat it.
    def self.observe_missing!(journal, records, keys)
      observed = records.select { |r| r["t"] == "observation" }.map { |r| r["turn"] }
      records.select { |r| TURN_ENDS.include?(r["t"]) && !observed.include?(r["turn"]) }.each do |closed|
        turn, attempt = closed.values_at("turn", "attempt")
        text = Conversation.observation(records, journal.blobs, keys: keys, turn: turn, attempt: attempt)
        journal.append_durable(:observation, turn: turn, content_ref: journal.blobs.put(text))
      end
    end

    def self.effect_lines(records, turn, attempt)
      lines = Conversation.effect_lines(records, turn: turn, attempt: attempt)
      mine = records.select { |r| r["turn"] == turn && r["attempt"] == attempt }
      mine.select { |r| r["t"] == "needs_attention" }.each do |attention|
        seq = attention["seq"]
        resolution = records.find { |r| r["t"] == "resolution" && r["turn"] == turn && r["seq"] == seq }
        note = "outcome=#{resolution ? resolution["outcome"] : "unknown"}"
        index = lines.index { |line| line.seq == seq }
        if index
          lines[index] = lines[index].with(note: note)
        else
          intent = mine.find { |r| r["t"] == "effect_intent" && r["seq"] == seq } || {}
          name = "#{intent["target"].to_s.delete_prefix("tool:")}.#{intent["method"]}"
          lines << Observation::EffectLine.new(seq: seq, name: name, status: "unknown", note: note)
        end
      end
      lines.sort_by(&:seq)
    end
  end
end
