# frozen_string_literal: true

module Rax
  module Script
    # The exact change list of a turn (design 6.4): which locals and
    # functions a snippet added or changed. A local changed when the graph
    # reachable from it changed, so a change made through an alias shows
    # under every name that reaches it.
    module Changes
      # kind: :added, :changed, :unknown (too large to compare), :removed,
      # :function_added, :function_changed. before and after are short texts.
      Change = Data.define(:kind, :name, :before, :after)
      # locals: name => [graph text or nil when too large, short text];
      # functions: name => source.
      Before = Data.define(:locals, :functions)

      SHORT_BYTES = 60
      SHORT_DEPTH = 3

      # What the environment is before the turn. max_nodes bounds the work
      # for all locals together; past it, locals are not compared.
      def self.capture(locals, functions, max_nodes:)
        budget = [max_nodes]
        texts = locals.to_h { |name, value| [name, [graph(value, budget), short(value)]] }
        Before.new(locals: texts, functions: functions.transform_values(&:source))
      end

      # The changes from before to the environment now, in the order of the
      # environment's names.
      def self.between(before, locals, functions, max_nodes:)
        budget = [max_nodes]
        changes = []
        locals.each do |name, value|
          old = before.locals[name]
          if old.nil?
            changes << Change.new(kind: :added, name: name, before: nil, after: short(value))
            next
          end

          now = graph(value, budget)
          if old[0].nil? || now.nil?
            changes << Change.new(kind: :unknown, name: name, before: old[1], after: short(value))
          elsif old[0] != now
            changes << Change.new(kind: :changed, name: name, before: old[1], after: short(value))
          end
        end
        (before.locals.keys - locals.keys).each do |name|
          changes << Change.new(kind: :removed, name: name, before: before.locals[name][1], after: nil)
        end
        functions.each do |name, function|
          old = before.functions[name]
          next if old == function.source

          kind = old ? :function_changed : :function_added
          changes << Change.new(kind: kind, name: name, before: nil, after: function.signature)
        end
        changes
      end

      def self.graph(value, budget)
        return nil if budget[0] <= 0

        text, used = Snapshot.value_text(value, max_nodes: budget[0])
        budget[0] -= used
        text
      rescue Snapshot::Error
        budget[0] = 0
        nil
      end

      # "Array(3) [1, 2, 3]" for containers, the inspect text for the rest.
      def self.short(value)
        text = Display.inspect(value, max_bytes: SHORT_BYTES, max_depth: SHORT_DEPTH, truncate: true)
        case value
        when Array then "Array(#{value.length}) #{text}"
        when Hash then "Hash(#{value.length}) #{text}"
        else text
        end
      end

      private_class_method :graph
    end
  end
end
