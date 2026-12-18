# frozen_string_literal: true

require "rax/value"
require "rax/effect_request"
require "rax/keyed"

module Rax
  # A request that leaves the interpreter (design 4.1). target names a
  # registered tool ("tool:notes", "clock", "random"); method is a String;
  # args is an Array of RAX values (keyword arguments arrive as a trailing
  # Hash with Symbol keys, as in Ruby).
  Effect = Data.define(:target, :method, :args) do
    def initialize(target:, method:, args: [])
      raise ArgumentError, "target must be a non-empty String" unless target.is_a?(String) && !target.empty?
      raise ArgumentError, "method must be a non-empty String" unless method.is_a?(String) && !method.empty?
      raise ArgumentError, "args must be an Array" unless args.is_a?(Array)

      super(target: target.dup.freeze, method: method.dup.freeze, args: args)
    end
  end

  # The outcome the handler resumes the task with (design 4.1).
  #   status: :ok | :denied | :error
  #   source: :live | :journal (replay)
  EffectResult = Data.define(:status, :value, :error, :source)

  # A denied effect, raised inside the task where it was performed; RAX
  # Script can rescue it (design 4.2).
  class Denied < StandardError; end

  # A failed effect (validation or a known adapter failure), raised inside the
  # task.
  class EffectError < StandardError; end

  # perform was called outside a task Fiber, for example from a child Fiber
  # of the task (design 4.5: only the task Fiber performs effects).
  class NotInTask < StandardError; end

  # The live run or a replay disagrees with the journal (design 7.6). Never
  # rescued by the task: the handler raises it outside the task Fiber.
  class Divergence < StandardError; end

  # An outward effect's outcome is unknown; the session needs the person
  # (design 4.4). Raised outside the task Fiber after needs_attention is
  # durable.
  class NeedsAttention < StandardError; end

  # An adapter raises this when the effect certainly did not happen; any
  # other exception from an outward adapter makes the outcome unknown.
  class AdapterError < StandardError; end

  # Performs effect from the current task Fiber and returns its value, or
  # raises Rax::Denied or Rax::EffectError (design 4.2). The task Fiber is
  # the one Rax::Effects::Handler#run created; it is marked in a fiber-local
  # variable, which child Fibers do not inherit, so a child cannot perform.
  def self.perform(effect)
    raise ArgumentError, "perform takes a Rax::Effect" unless effect.is_a?(Effect)

    task = Thread.current[Effects::TASK_KEY]
    raise NotInTask, "Rax.perform outside a task Fiber" unless task

    result = Fiber.yield(Effects::Request.new(task, effect))
    case result.status
    when :ok then result.value
    when :denied then raise Denied, result.error
    else raise EffectError, result.error
    end
  end

  # Performs several effects as one batch (design 4.5) and returns their
  # EffectResults in order; nothing is raised for a denied or failed one.
  # positions (default 0, 1, ...) are journaled as each record's path: the
  # place of the child that asked for the effect.
  def self.perform_batch(effects, positions = (0...effects.length).to_a)
    unless effects.is_a?(Array) && !effects.empty? && effects.all?(Effect)
      raise ArgumentError, "perform_batch takes a non-empty Array of Rax::Effect"
    end
    unless positions.is_a?(Array) && positions.length == effects.length && positions.all?(Integer)
      raise ArgumentError, "perform_batch takes one Integer position per effect"
    end

    task = Thread.current[Effects::TASK_KEY]
    raise NotInTask, "Rax.perform_batch outside a task Fiber" unless task

    Fiber.yield(Effects::Request.new(task, Effects::Batch.new(effects: effects.dup.freeze, positions: positions.dup.freeze)))
  end

  module Effects
    TASK_KEY = :__rax_task
    Request = Data.define(:task, :effect)

    # The effect classes of design 4.4 and the durability of their records.
    CLASSES = %i[recorded read outward].freeze

    # The effects of one concurrently step and the child position of each.
    Batch = Data.define(:effects, :positions)

    # A parameter of a tool method. type is one of TYPES; a keyword
    # parameter arrives in a trailing Hash with Symbol keys.
    Param = Data.define(:name, :type, :required, :keyword) do
      def initialize(name:, type:, required: true, keyword: false)
        raise ArgumentError, "unknown parameter type #{type.inspect}" unless TYPES.key?(type)

        super(name: name.to_s.dup.freeze, type: type, required: required, keyword: keyword)
      end

      def accepts?(value)
        TYPES.fetch(type).call(value)
      end
    end

    TYPES = {
      string: ->(v) { v.is_a?(String) }, integer: ->(v) { v.is_a?(Integer) }, float: ->(v) { v.is_a?(Float) },
      number: ->(v) { v.is_a?(Integer) || v.is_a?(Float) }, boolean: ->(v) { v == true || v == false },
      symbol: ->(v) { v.is_a?(Symbol) }, array: ->(v) { v.is_a?(Array) }, hash: ->(v) { v.is_a?(Hash) },
      any: ->(_v) { true },
    }.freeze

    # One method of a tool (its manifest entry, design 5.4): its effect
    # class, its parameters (or only an arity), and a line of documentation
    # for help.
    MethodSpec = Data.define(:effect_class, :arity, :params, :doc) do
      def initialize(effect_class:, arity: nil, params: nil, doc: nil)
        raise ArgumentError, "unknown effect class #{effect_class.inspect}" unless CLASSES.include?(effect_class)
        raise ArgumentError, "give params or arity" if params.nil? == arity.nil?
        raise ArgumentError, "arity must be a Range of Integers" unless arity.nil? || arity.is_a?(Range)

        if params
          positional = params.reject(&:keyword)
          required = positional.count(&:required)
          arity = required..(positional.length + (params.any?(&:keyword) ? 1 : 0))
        end
        super(effect_class: effect_class, arity: arity, params: params&.dup&.freeze, doc: doc&.dup&.freeze)
      end

      # nil when args match the parameters, else what is wrong (a message
      # without the values).
      def check(args)
        return nil unless params

        positional = params.reject(&:keyword)
        keywords = params.select(&:keyword)
        given = args.dup
        options = keywords.any? && given.length > positional.count(&:required) && given.last.is_a?(Hash) ? given.pop : {}
        return "wrong number of arguments" if given.length > positional.length

        positional.each_with_index do |param, i|
          next if i >= given.length && !param.required
          return "missing argument #{param.name}" if i >= given.length
          return "#{param.name} must be #{article(param.type)}" unless param.accepts?(given[i])
        end
        unknown = options.keys.reject { |key| key.is_a?(Symbol) && keywords.any? { |k| k.name == key.name } }
        return "unknown keyword #{unknown.first.inspect[0, 40]}" unless unknown.empty?

        keywords.each do |param|
          key = param.name.to_sym
          return "missing keyword #{param.name}:" if param.required && !options.key?(key)
          return "#{param.name}: must be #{article(param.type)}" if options.key?(key) && !param.accepts?(options[key])
        end
        nil
      end

      # The manifest entry as JSON values (kept in the journal's session
      # configuration, so replay can validate without the adapters).
      def to_tree
        { "effect_class" => effect_class.to_s, "arity" => [arity.min, arity.max], "doc" => doc,
          "params" => params&.map { |p| { "name" => p.name, "type" => p.type.to_s, "required" => p.required, "keyword" => p.keyword } } }
      end

      def self.from_tree(tree)
        params = tree["params"]&.map do |p|
          Param.new(name: p.fetch("name"), type: TYPES.keys.find { |t| t.to_s == p.fetch("type") } || p.fetch("type"),
                    required: p.fetch("required"), keyword: p.fetch("keyword"))
        end
        effect_class = CLASSES.find { |c| c.to_s == tree.fetch("effect_class") } || tree.fetch("effect_class")
        if params
          new(effect_class: effect_class, params: params, doc: tree["doc"])
        else
          first, last = tree.fetch("arity")
          new(effect_class: effect_class, arity: first..last, doc: tree["doc"])
        end
      end

      # The signature help shows: "write(text: String) -> outward".
      def signature(name)
        parts =
          if params
            params.map do |param|
              type = param.type.to_s.capitalize
              text = param.keyword ? "#{param.name}: #{type}" : "#{param.name} (#{type})"
              param.required ? text : "#{text}?"
            end
          else
            ["#{arity.min}..#{arity.max} arguments"]
          end
        line = "#{name}(#{parts.join(", ")}) -> #{effect_class}"
        doc ? "#{line}  # #{doc}" : line
      end

      private

      def article(type)
        type == :any ? "a value" : "#{%i[integer array].include?(type) ? "an" : "a"} #{type.to_s.capitalize}"
      end
    end

    # A registered target: its methods and the adapter that executes them.
    # adapter.call(method, args) returns a RAX value or raises.
    Tool = Data.define(:target, :specs, :adapter) do
      def initialize(target:, specs:, adapter:)
        unless specs.is_a?(Hash) && specs.all? { |k, v| k.is_a?(String) && v.is_a?(MethodSpec) }
          raise ArgumentError, "specs must map method names to MethodSpecs"
        end
        raise ArgumentError, "adapter must respond to call" unless adapter.respond_to?(:call)

        super(target: target.dup.freeze, specs: specs.dup.freeze, adapter: adapter)
      end
    end

    # The tools' manifests as JSON values, sorted by target.
    def self.manifest(tools)
      tools.sort_by(&:target).map do |tool|
        [tool.target, tool.specs.sort.map { |method, spec| [method, spec.to_tree] }]
      end
    end

    # Tools rebuilt from a manifest, with an adapter that refuses to run:
    # for replay, which takes every result from the journal.
    def self.replay_tools(manifest)
      refuse = ->(_method, _args) { raise AdapterError, "a replayed effect never runs its adapter" }
      manifest.map do |target, specs|
        Tool.new(target: target, specs: specs.to_h { |method, tree| [method, MethodSpec.from_tree(tree)] }, adapter: refuse)
      end
    end

    # The clock as an effect (design 5.8): clock.now is the UTC time as
    # ISO 8601 text with milliseconds.
    def self.clock_tool(clock = -> { Time.now })
      Tool.new(
        target: "clock",
        specs: { "now" => MethodSpec.new(effect_class: :recorded, arity: 0..0) },
        adapter: ->(_method, _args) { clock.call.utc.strftime("%Y-%m-%dT%H:%M:%S.%LZ") },
      )
    end

    # Entropy as an effect (design 5.8): random.rand(n) is an Integer in
    # 0...n; random.hex(n) is n random bytes as lower-case hex (a RAX String
    # must be valid UTF-8, so raw bytes are not offered).
    RANDOM_LIMIT = 2**64
    HEX_LIMIT = 1024

    def self.random_tool(source = Random.new)
      adapter = lambda do |method, args|
        n = args[0]
        case method
        when "rand"
          raise AdapterError, "rand takes an Integer in 1..2**64" unless n.is_a?(Integer) && n.between?(1, RANDOM_LIMIT)

          source.rand(n)
        when "hex"
          raise AdapterError, "hex takes an Integer in 1..#{HEX_LIMIT}" unless n.is_a?(Integer) && n.between?(1, HEX_LIMIT)

          source.bytes(n).unpack1("H*")
        end
      end
      Tool.new(
        target: "random",
        specs: { "rand" => MethodSpec.new(effect_class: :recorded, arity: 1..1),
                 "hex" => MethodSpec.new(effect_class: :recorded, arity: 1..1) },
        adapter: adapter,
      )
    end

    # The default policy hook until core/S11: read and recorded effects are
    # allowed, outward effects ask. Returns [verdict, rule].
    DEFAULT_POLICY = lambda do |_effect, effect_class|
      effect_class == :outward ? [:ask, "default_outward"] : [:allow, "default_#{effect_class}"]
    end

    # Without an approver every ask is denied (fail closed).
    DENY_ALL = ->(_effect, _payload_mac) { :deny }
  end
end

require "rax/effects/handler"
require "rax/effects/recording"
