# frozen_string_literal: true

module Rax
  # RAX Script: the subset of Ruby the LLM writes, parsed by Prism and
  # interpreted, never eval'd (design 5). core/S4 builds the nodes, values,
  # control flow, errors and the step budget; core/S5 the full method tables
  # and the other budgets; core/S6 capabilities; core/S7 functions and
  # snapshots.
  module Script
    PRISM_VERSION = "1.8.2"

    # Per-turn budgets (design 5.6). Defaults are starting points; core/S5
    # measures the worst cases and the person sets the values.
    Limits = Data.define(:max_steps, :max_source_bytes, :max_ast_depth, :max_int_bits, :max_string_bytes,
                         :max_collection_length) do
      def initialize(max_steps: 1_000_000, max_source_bytes: 32 * 1024, max_ast_depth: 100, max_int_bits: 8192,
                     max_string_bytes: 1024 * 1024, max_collection_length: 100_000)
        super
      end
    end

    # The result of a turn's interpretation.
    #   status: :ok | :error (an uncaught RAX error) | :syntax | :unsupported | :budget | :internal
    #   value: the last statement's value when :ok
    #   error: the text the LLM sees (design 5.5), or nil
    Outcome = Data.define(:status, :value, :error, :steps)

    # A Hash key of RAX Script: a scalar (design 5.2).
    def self.hash_key?(key)
      key.nil? || key == true || key == false || key.is_a?(Integer) || key.is_a?(Float) ||
        key.instance_of?(String) || key.is_a?(Symbol)
    end

    # Interprets source against locals (a Hash of name => RAX value, changed
    # in place). On anything but :ok the locals may be partly changed; the
    # session restores its last snapshot (design 5.7).
    def self.run(source, locals: {}, limits: Limits.new)
      program = Parser.parse(source, locals: locals.keys, limits: limits)
      interpreter = Interpreter.new(source: source, locals: locals, limits: limits)
      value = interpreter.run(program)
      Outcome.new(status: :ok, value: value, error: nil, steps: interpreter.steps)
    rescue RaxError, Fatal => e
      status =
        case e
        when RaxError then :error
        when SyntaxError then :syntax
        when Unsupported then :unsupported
        when BudgetExceeded then :budget
        else :internal
        end
      Outcome.new(status: status, value: nil, error: Render.error(source.to_s, e), steps: interpreter&.steps || 0)
    end
  end
end

require "rax/script/errors"
require "rax/script/display"
require "rax/script/methods"
require "rax/script/parser"
require "rax/script/interpreter"
