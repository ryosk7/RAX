# frozen_string_literal: true

require "rax/effects"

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
    #   max_value_depth / max_value_nodes: nesting and tree size a value may
    #     have when it is compared, hashed, flattened or printed
    #   max_alloc_bytes: logical bytes of fresh values per turn
    #   regexp_timeout: seconds, a backstop; linear-time regexps only
    #   max_wall_ms: a wall-clock backstop (nil: none); not deterministic
    Limits = Data.define(:max_steps, :max_source_bytes, :max_ast_depth, :max_int_bits, :max_string_bytes,
                         :max_collection_length, :max_value_depth, :max_value_nodes, :max_alloc_bytes,
                         :regexp_timeout, :max_wall_ms, :max_output_bytes, :max_effects, :max_eval_depth,
                         :max_functions, :max_effect_ms) do
      def initialize(max_steps: 1_000_000, max_source_bytes: 32 * 1024, max_ast_depth: 100, max_int_bits: 8192,
                     max_string_bytes: 1024 * 1024, max_collection_length: 100_000, max_value_depth: 100,
                     max_value_nodes: 1_000_000, max_alloc_bytes: 64 * 1024 * 1024, regexp_timeout: 0.1,
                     max_wall_ms: nil, max_output_bytes: 64 * 1024, max_effects: 1000, max_eval_depth: 128,
                     max_functions: 100, max_effect_ms: nil)
        super
      end
    end

    # The result of a turn's interpretation.
    #   status: :ok | :error (an uncaught RAX error) | :syntax | :unsupported | :budget | :internal
    #   value: the last statement's value when :ok
    #   error: the text the LLM sees (design 5.5), or nil
    #   output: what puts, print and p wrote (cut at max_output_bytes)
    #   output_truncated: whether it was cut
    #   finished: whether the snippet called finish! (value is the answer)
    #   effects: how many effects it performed
    Outcome = Data.define(:status, :value, :error, :steps, :output, :output_truncated, :finished, :effects)

    # A Hash key of RAX Script: a scalar (design 5.2).
    def self.hash_key?(key)
      key.nil? || key == true || key == false || key.is_a?(Integer) || key.is_a?(Float) ||
        key.instance_of?(String) || key.is_a?(Symbol)
    end

    # Interprets source against locals (a Hash of name => RAX value, changed
    # in place). On anything but :ok the locals may be partly changed; the
    # session restores its last snapshot (design 5.7). tools are the granted
    # Rax::Effects::Tool objects (only their targets and specs are used);
    # calling one performs an effect, so a snippet that uses them must run in
    # a task of Rax::Effects::Handler.
    #
    # functions (name => Func) is changed in place too, by def.
    def self.run(source, locals: {}, functions: {}, limits: Limits.new, tools: [])
      parsed = Parser.parse(source, locals: locals.keys, limits: limits)
      interpreter = Interpreter.new(source: source, locals: locals, functions: functions, limits: limits, tools: tools)
      value = interpreter.run(parsed)
      outcome(interpreter, status: :ok, value: value, error: nil)
    rescue SystemStackError
      # A backstop: max_eval_depth is set to stay inside a task Fiber's
      # default stack (measured: E29), so this means the limits were raised
      # without a larger RUBY_FIBER_VM_STACK_SIZE.
      error = BudgetExceeded.new("the Ruby stack ran out (max_eval_depth #{limits.max_eval_depth} is too high for " \
                                 "this stack)", line: 1)
      outcome(interpreter, status: :budget, value: nil, error: Render.error(source.to_s, error))
    rescue RaxError, Fatal => e
      status =
        case e
        when RaxError then :error
        when SyntaxError then :syntax
        when Unsupported then :unsupported
        when BudgetExceeded then :budget
        else :internal
        end
      outcome(interpreter, status: status, value: nil, error: Render.error(source.to_s, e))
    end

    def self.outcome(interpreter, status:, value:, error:)
      Outcome.new(status: status, value: value, error: error, steps: interpreter&.steps || 0,
                  output: interpreter&.output || +"", output_truncated: interpreter&.output_truncated || false,
                  finished: interpreter&.finished || false, effects: interpreter&.effects || 0)
    end
    private_class_method :outcome
  end
end

require "rax/script/errors"
require "rax/script/display"
require "rax/script/format"
require "rax/script/methods"
require "rax/script/parser"
require "rax/script/interpreter"
require "rax/script/snapshot"
require "rax/script/changes"
