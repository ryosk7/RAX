# frozen_string_literal: true

require "rax/effects"

module Rax
  # The effect policy (design 8): rules over target, method and a predicate
  # on the arguments, each with a verdict; of the rules that match, the
  # strongest verdict wins (deny > ask > allow), and with none the default
  # of the effect class applies (read and recorded allow, outward asks).
  # Unknown targets never get here: the handler refuses them first.
  # Policy#call(effect, effect_class) -> [verdict, rule name].
  class Policy
    VERDICTS = %i[allow ask deny].freeze
    STRENGTH = { allow: 0, ask: 1, deny: 2 }.freeze
    DEFAULTS = { read: :allow, recorded: :allow, outward: :ask }.freeze

    # target and method: a String, an Array of Strings, or "*". matching:
    # nil, or a callable taking the effect's arguments (frozen RAX values)
    # and returning truthy when the rule applies; it is the person's own code.
    Rule = Data.define(:name, :target, :method, :matching, :verdict) do
      def initialize(name:, verdict:, target: "*", method: "*", matching: nil)
        raise ArgumentError, "a rule's verdict is allow, ask or deny" unless VERDICTS.include?(verdict)
        raise ArgumentError, "a rule needs a name" unless name.is_a?(String) && !name.empty?

        super(name: name.dup.freeze, target: target, method: method, matching: matching, verdict: verdict)
      end

      def match?(effect)
        matches(target, effect.target) && matches(method, effect.method) && (matching.nil? || matching.call(effect.args))
      end

      private

      def matches(pattern, value)
        pattern == "*" || pattern == value || (pattern.is_a?(Array) && pattern.include?(value))
      end
    end

    def initialize(rules = [])
      raise ArgumentError, "rules are Policy::Rule" unless rules.all?(Rule)

      names = rules.map(&:name)
      raise ArgumentError, "rule names must be unique" unless names.uniq.length == names.length

      @rules = rules.dup.freeze
    end

    def call(effect, effect_class)
      matched = @rules.select { |rule| rule.match?(effect) }
      return [DEFAULTS.fetch(effect_class), "default_#{effect_class}"] if matched.empty?

      strongest = matched.max_by { |rule| STRENGTH.fetch(rule.verdict) }
      [strongest.verdict, strongest.name]
    end
  end
end
