# frozen_string_literal: true

require "json"
require "rax/effects"
require "rax/loop"
require "rax/script"

module Rax
  # Replay verification (design 7.6): every finished turn of a session runs
  # again from the snapshot before it, with the journal's effect results,
  # and must produce the same effect requests, outcome, output and snapshot.
  # Reports name the turn and the field, never values.
  module Audit
    Report = Data.define(:turns, :divergences)
    Difference = Data.define(:turn, :attempt, :field, :detail)

    def self.replay(records, blobs, keys:)
      open = records.find { |r| r["t"] == "session_open" }
      raise ArgumentError, "the journal has no session_open" unless open

      config = JSON.parse(text(blobs, open.fetch("config_ref")))
      tools = Effects.replay_tools(config.fetch("tools"))
      limits = Script::Limits.new(**config.fetch("limits").transform_keys(&:to_sym))
      snapshot = Script::Snapshot.encode(locals: {}, functions: {})
      differences = []
      turns = 0
      records.each do |begin_record|
        next unless begin_record["t"] == "turn_begin"

        turn, attempt = begin_record.values_at("turn", "attempt")
        mine = records.select { |r| r["turn"] == turn && r["attempt"] == attempt }
        finished = mine.find { |r| r["t"] == "turn_end" }
        commit = mine.find { |r| r["t"] == "turn_commit" }
        next unless finished # an interrupted turn has nothing to compare

        turns += 1
        found = replay_turn(blobs, keys, tools, limits, snapshot, records, begin_record, finished, commit)
        differences.concat(found.map { |field, detail| Difference.new(turn: turn, attempt: attempt, field: field, detail: detail) })
        snapshot = text(blobs, commit["snapshot_ref"]) if commit
      end
      Report.new(turns: turns, divergences: differences)
    end

    def self.replay_turn(blobs, keys, tools, limits, snapshot, records, begin_record, finished, commit)
      turn, attempt = begin_record.values_at("turn", "attempt")
      code = text(blobs, begin_record.fetch("code_ref"))
      return [["code_digest", "the snippet does not match its digest"]] unless Keyed.code_digest(keys, code) == begin_record["code_digest"]

      state = Script::Snapshot.decode(snapshot, limits: limits)
      recording = Effects::Recording.from_journal(records, blobs, turn: turn, attempt: attempt)
      if timed_out?(blobs, finished)
        # Time is not replayed: check the effects it performed up to the
        # step it stopped at, and nothing else.
        limits = limits.with(max_wall_ms: nil, max_effect_ms: nil, max_steps: finished["steps"])
        recording.allow_fewer!
        handler = Effects::Handler.new(keys: keys, tools: tools, replay: recording)
        begin
          handler.run(turn: turn, attempt: attempt) do
            Script.run(code, locals: state.locals, functions: state.functions, limits: limits, tools: tools)
          end
        rescue Divergence => e
          return [["effects", e.message]]
        end
        return []
      end
      handler = Effects::Handler.new(keys: keys, tools: tools, replay: recording)
      outcome = begin
        handler.run(turn: turn, attempt: attempt) do
          Script.run(code, locals: state.locals, functions: state.functions, limits: limits, tools: tools)
        end
      rescue Divergence => e
        return [["effects", e.message]]
      end
      if outcome.status == :ok && commit.nil? && finished["status"] == "budget"
        # The loop could not keep the environment (design 5.6): the same
        # encoding must fail again.
        begin
          Script::Snapshot.encode(locals: state.locals, functions: state.functions, max_nodes: limits.max_value_nodes)
        rescue Script::Snapshot::Error
          return []
        end
      end
      found = []
      found << ["status", "#{outcome.status} instead of #{finished["status"]}"] unless outcome.status.to_s == finished["status"]
      found << %w[output differs] unless outcome.output.b == blobs.get(finished.fetch("output_ref"))
      found << %w[steps differ] unless outcome.steps == finished["steps"]
      if outcome.status == :ok && finished["value_ref"]
        value = Script::Snapshot.value_text(outcome.value, max_nodes: limits.max_value_nodes).first
        found << %w[value differs] unless value.b == blobs.get(finished["value_ref"])
      elsif finished["error_ref"]
        found << %w[error differs] unless outcome.error.to_s.b == blobs.get(finished["error_ref"])
      end
      if commit && outcome.status == :ok
        after = Script::Snapshot.encode(locals: state.locals, functions: state.functions, max_nodes: limits.max_value_nodes)
        found << %w[snapshot differs] unless after.b == blobs.get(commit.fetch("snapshot_ref"))
      end
      found
    end

    def self.text(blobs, name)
      blobs.get(name).dup.force_encoding(Encoding::UTF_8)
    end

    TIME_BUDGETS = /\A[^\n]*: (wall time|effect time) of \d+ ms exceeded \(BudgetExceeded\)/

    def self.timed_out?(blobs, finished)
      finished["status"] == "budget" && finished["error_ref"] && TIME_BUDGETS.match?(text(blobs, finished["error_ref"]))
    end

    private_class_method :replay_turn, :text, :timed_out?
  end
end
