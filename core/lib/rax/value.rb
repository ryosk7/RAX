# frozen_string_literal: true

require "rax/canonical_json"

module Rax
  # RAX values and their canonical encoding (design 5.2, 5.7).
  #
  # A RAX value is nil, true, false, an Integer, a Float, a valid UTF-8
  # String, a Symbol, an Array of RAX values, a Hash whose keys are scalars
  # (nil, true, false, Integer, Float, String, Symbol) and whose values are
  # RAX values, or a Range of Integers (either end may be nil). Capabilities,
  # error values and Regexps are not payload values: an adapter never
  # receives them (the snapshot encoding, Rax::Script::Snapshot, holds them).
  #
  # The encoding is a JSON-compatible tree that Rax::CanonicalJSON accepts and
  # that never loses a distinction Ruby makes:
  #
  #   Integer within +-2**53   a JSON number
  #   Integer beyond            {"$i" => "<decimal>"}
  #   Float (every one)         {"$f" => Float#to_s}, so 1.0 != 1 and -0.0, NaN
  #                             and Infinity survive
  #   String                    a JSON string
  #   Symbol                    {"$s" => name}
  #   Array                     a JSON array
  #   Hash                      {"$h" => [[key, value], ...]} in insertion order
  #   Range                     {"$r" => [first, last, exclude_end]}
  #
  # Every JSON object in an encoding is a tag with exactly one "$" key, so no
  # String can be mistaken for a tag. This tree form is used for effect
  # payloads; the snapshot form with shared references is core/S7.
  module Value
    class Error < ArgumentError; end

    SAFE_INTEGER = 2**53
    DEFAULT_MAX_DEPTH = 64
    # A value shared many times is encoded once per reference: an Array
    # holding the same Array twice at each of 60 levels would expand to
    # 2**60 nodes. The encoding stops at this many nodes.
    DEFAULT_MAX_NODES = 1_000_000

    SCALAR_KEY = ->(key) { key.nil? || key == true || key == false || key.is_a?(Integer) || key.is_a?(Float) || key.instance_of?(String) || key.is_a?(Symbol) }
    private_constant :SCALAR_KEY

    # The encoding of value. Raises Value::Error when value is not a RAX
    # value, is cyclic or nests deeper than max_depth. Error messages name the
    # position and the class, never the content.
    def self.encode(value, max_depth: DEFAULT_MAX_DEPTH, max_nodes: DEFAULT_MAX_NODES)
      budget = [max_nodes]
      encode_at(value, "$", 0, [max_depth, budget], {}.compare_by_identity)
    end

    # The canonical JSON text of value's encoding.
    def self.canonical(value, max_depth: DEFAULT_MAX_DEPTH, max_nodes: DEFAULT_MAX_NODES)
      CanonicalJSON.generate(encode(value, max_depth: max_depth, max_nodes: max_nodes))
    end

    # The value an encoding stands for, with fresh, unfrozen Strings, Arrays
    # and Hashes. Raises Value::Error on anything that is not an encoding.
    def self.decode(tree)
      case tree
      when nil, true, false
        tree
      when String
        tree.dup
      when Integer
        raise Error, "integer beyond 2**53 must be tagged" if tree.abs > SAFE_INTEGER

        tree
      when Array
        tree.map { |element| decode(element) }
      when Hash
        decode_tag(tree)
      else
        raise Error, "not an encoding: #{tree.class}"
      end
    end

    def self.value?(value)
      encode(value)
      true
    rescue Error
      false
    end

    def self.encode_at(value, path, depth, caps, ancestors)
      budget = caps[1]
      budget[0] -= 1
      raise Error, "#{path}: the value has more than #{DEFAULT_MAX_NODES} nodes" if budget[0].negative?

      case value
      when nil, true, false
        value
      when Integer
        value.abs <= SAFE_INTEGER ? value : { "$i" => value.to_s }
      when Float
        { "$f" => value.to_s }
      when String
        raise Error, "#{path}: #{short_class(value)} is not a RAX value" unless value.instance_of?(String)
        unless value.encoding == Encoding::UTF_8 && value.valid_encoding?
          raise Error, "#{path}: String must be valid UTF-8"
        end

        value.dup
      when Symbol
        { "$s" => value.name.dup }
      when Range
        raise Error, "#{path}: #{short_class(value)} is not a RAX value" unless value.instance_of?(Range)

        [value.begin, value.end].each do |bound|
          raise Error, "#{path}: Range bounds must be Integers or nil" unless bound.nil? || bound.is_a?(Integer)
        end
        { "$r" => [encode_at(value.begin, path, depth, caps, ancestors),
                   encode_at(value.end, path, depth, caps, ancestors), value.exclude_end?] }
      when Array, Hash
        container(value, path, depth, caps, ancestors)
      else
        raise Error, "#{path}: #{short_class(value)} is not a RAX value"
      end
    end

    # The class name without RAX's own namespaces (Rax::Script::Cap -> Cap).
    def self.short_class(value)
      value.class.name.to_s.delete_prefix("Rax::Script::").delete_prefix("Rax::")
    end

    def self.container(value, path, depth, caps, ancestors)
      max_depth = caps[0]
      raise Error, "#{path}: nested deeper than #{max_depth}" if depth >= max_depth
      raise Error, "#{path}: cyclic value" if ancestors.key?(value)
      unless value.instance_of?(Array) || value.instance_of?(Hash)
        raise Error, "#{path}: #{short_class(value)} is not a RAX value"
      end

      ancestors[value] = true
      encoded =
        if value.is_a?(Array)
          value.each_with_index.map { |element, i| encode_at(element, "#{path}[#{i}]", depth + 1, caps, ancestors) }
        else
          raise Error, "#{path}: Hash with a default value or proc" unless value.default.nil? && value.default_proc.nil?
          raise Error, "#{path}: compare_by_identity Hash" if value.compare_by_identity?

          pairs = value.each_with_index.map do |(key, element), i|
            raise Error, "#{path}: Hash key #{i} is a #{key.class}; keys must be scalars" unless SCALAR_KEY.call(key)

            [encode_at(key, "#{path}{key #{i}}", depth + 1, caps, ancestors),
             encode_at(element, "#{path}{value #{i}}", depth + 1, caps, ancestors)]
          end
          { "$h" => pairs }
        end
      ancestors.delete(value)
      encoded
    end

    def self.decode_tag(tree)
      raise Error, "an encoded object must have exactly one tag" unless tree.size == 1

      tag, body = tree.first
      case tag
      when "$i"
        number = Integer(body, 10) if body.is_a?(String) && body.match?(/\A-?[1-9][0-9]*\z/)
        raise Error, "$i must be the decimal text of an Integer beyond 2**53" unless number && number.abs > SAFE_INTEGER

        number
      when "$f"
        decode_float(body)
      when "$s"
        raise Error, "$s must be a String" unless body.is_a?(String)

        body.to_sym
      when "$h"
        raise Error, "$h must be an Array of pairs" unless body.is_a?(Array) && body.all? { |p| p.is_a?(Array) && p.size == 2 }

        body.each_with_object({}) do |(key, element), hash|
          k = decode(key)
          raise Error, "$h key is not a scalar" unless SCALAR_KEY.call(k)
          raise Error, "$h has a duplicate key" if hash.key?(k)

          hash[k] = decode(element)
        end
      when "$r"
        unless body.is_a?(Array) && body.size == 3 && [true, false].include?(body[2]) &&
               body[0, 2].all? { |b| b.nil? || b.is_a?(Integer) || b.is_a?(Hash) }
          raise Error, "$r must be [first, last, exclude_end]"
        end

        first, last = body[0, 2].map { |b| decode(b) }
        raise Error, "$r bounds must be Integers or nil" unless [first, last].all? { |b| b.nil? || b.is_a?(Integer) }

        Range.new(first, last, body[2])
      else
        raise Error, "unknown tag"
      end
    end

    FLOAT_TEXT = /\A-?(?:[0-9]+\.[0-9]+(?:e[+-][0-9]+)?|Infinity)\z|\ANaN\z/

    def self.decode_float(body)
      raise Error, "$f must be Float#to_s text" unless body.is_a?(String) && FLOAT_TEXT.match?(body)

      float =
        case body
        when "NaN" then Float::NAN
        when "Infinity" then Float::INFINITY
        when "-Infinity" then -Float::INFINITY
        else Float(body)
        end
      raise Error, "$f is not in Float#to_s form" unless float.to_s == body

      float
    end

    private_class_method :encode_at, :container, :decode_tag, :decode_float, :short_class
  end
end
