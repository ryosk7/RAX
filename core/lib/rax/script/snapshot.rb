# frozen_string_literal: true

require "json"
require "rax/canonical_json"
require "rax/value"

module Rax
  module Script
    # The snapshot of an environment (design 5.7): canonical JSON of its
    # object graph, so a restored environment behaves as the live one,
    # aliasing, cycles, frozen Strings, -0.0 and large Integers included.
    #
    #   {"format": "rax-snapshot/1",
    #    "objects": [{"a": [item, ...]} | {"h": [[item, item], ...]} | {"s": "text"}, ...],
    #    "locals": [[name, item], ...],
    #    "functions": [[name, signature, source], ...]}
    #
    # An object may carry "frozen": true. An item is nil, true, false, an
    # Integer within +-2**53, or one tag:
    #
    #   {"$ref": id}            an Array, Hash or unfrozen String of objects
    #   {"$i": "<decimal>"}     an Integer beyond +-2**53
    #   {"$f": Float#to_s}      a Float
    #   {"$s": name}            a Symbol
    #   {"$fs": "text"}         a frozen String (immutable, and its identity
    #                           cannot be observed: Ruby interns Hash keys)
    #   {"$r": [first, last, exclude_end]}
    #   {"$re": [source, options]}
    #   {"$cap": [name, target]}
    #   {"$err": [class name, message]}
    #
    # Objects are numbered breadth first from the locals in order, so the
    # same graph always has the same text, and neither side recurses: a deep
    # value cannot overflow the stack. decode accepts only that canonical
    # text (it encodes what it built and compares).
    module Snapshot
      class Error < ArgumentError; end

      FORMAT = "rax-snapshot/1"
      State = Data.define(:locals, :functions)
      # i, x, m, and the fixed encoding Ruby sets for a non-ASCII pattern.
      REGEXP_OPTIONS = Regexp::IGNORECASE | Regexp::EXTENDED | Regexp::MULTILINE | Regexp::FIXEDENCODING
      JSON_NESTING = 12

      # The canonical text of the environment. Raises Error when it holds
      # something that is not a RAX value, or is larger than max_nodes
      # objects and items or max_bytes of text.
      def self.encode(locals:, functions: {}, max_nodes: 1_000_000, max_bytes: 16 * 1024 * 1024)
        encoder = Encoder.new(max_nodes)
        roots = locals.map do |name, value|
          raise Error, "local names must be Strings" unless name.instance_of?(String)

          [name, encoder.item(value, "local #{name}")]
        end
        encoder.drain
        funcs = functions.map do |name, function|
          unless function.is_a?(Func) && function.name == name && [function.signature, function.source].all?(String)
            raise Error, "function #{name} is not a Func of that name"
          end

          [name, function.signature, function.source]
        end
        text = CanonicalJSON.generate({ "format" => FORMAT, "objects" => encoder.objects, "locals" => roots,
                                        "functions" => funcs })
        raise Error, "the environment's snapshot is #{text.bytesize} bytes; the limit is #{max_bytes}" if text.bytesize > max_bytes

        text
      end

      # The canonical text of one value's graph and how many objects and
      # items it took (for the change list, core/S7).
      def self.value_text(value, max_nodes:)
        encoder = Encoder.new(max_nodes)
        root = encoder.item(value, "value")
        encoder.drain
        [CanonicalJSON.generate([root, encoder.objects]), max_nodes - encoder.budget]
      end

      # The value a value_text stands for (a turn's value in the journal).
      def self.decode_value(text, limits:)
        tree = JSON.parse(text, max_nesting: JSON_NESTING, allow_nan: false, create_additions: false)
        raise Error, "a value text is [root, objects]" unless tree.is_a?(Array) && tree.length == 2

        document = CanonicalJSON.generate({ "format" => FORMAT, "objects" => tree[1], "locals" => [["value", tree[0]]],
                                            "functions" => [] })
        decode(document, limits: limits).locals.fetch("value")
      rescue JSON::ParserError, JSON::NestingError, CanonicalJSON::Error
        raise Error, "not a value text"
      end

      # The environment a snapshot stands for, as fresh objects. Raises
      # Error on anything that encode would not have produced.
      def self.decode(text, limits:, max_bytes: 16 * 1024 * 1024)
        raise Error, "a snapshot is a String" unless text.is_a?(String)
        raise Error, "the snapshot is #{text.bytesize} bytes; the limit is #{max_bytes}" if text.bytesize > max_bytes

        tree = begin
          JSON.parse(text, max_nesting: JSON_NESTING, allow_nan: false, create_additions: false)
        rescue JSON::ParserError, JSON::NestingError => e
          raise Error, "the snapshot is not JSON (#{e.class})"
        end
        state = Decoder.new(tree, limits).state
        again = encode(locals: state.locals, functions: state.functions, max_nodes: Float::INFINITY, max_bytes: max_bytes)
        raise Error, "the snapshot is not in canonical form" unless again == text

        state
      end

      # Walks the graph breadth first, numbering objects as it meets them.
      class Encoder
        attr_reader :objects, :budget

        def initialize(max_nodes)
          @ids = {}.compare_by_identity
          @objects = []
          @queue = []
          @budget = max_nodes
        end

        def drain
          until @queue.empty?
            value = @queue.shift
            @objects[@ids[value]] = object(value)
          end
        end

        def item(value, where)
          spend
          case value
          when nil, true, false then value
          when Integer then value.abs <= Value::SAFE_INTEGER ? value : { "$i" => value.to_s }
          when Float then { "$f" => value.to_s }
          when Symbol then { "$s" => value.name.dup }
          when String
            text!(value, where)
            value.frozen? ? { "$fs" => value.dup } : reference(value)
          when Array, Hash
            raise Error, "#{where}: #{value.class} subclass" unless value.instance_of?(Array) || value.instance_of?(Hash)

            reference(value)
          when Range
            range(value, where)
          when Regexp
            unless value.instance_of?(Regexp) && (value.options & ~REGEXP_OPTIONS).zero? && value.frozen?
              raise Error, "#{where}: Regexp with unsupported options"
            end

            { "$re" => [text!(value.source.dup.force_encoding(Encoding::UTF_8), where), value.options] }
          when Cap then { "$cap" => [text!(value.name, where).dup, text!(value.target, where).dup] }
          when ErrorValue then { "$err" => [text!(value.class_name, where).dup, text!(value.message, where).dup] }
          else raise Error, "#{where}: #{value.class.name} is not a RAX value"
          end
        end

        private

        def spend
          @budget -= 1
          raise Error, "the environment has more than its node limit of objects and items" if @budget.negative?
        end

        def reference(value)
          id = @ids[value]
          unless id
            id = @objects.length
            @ids[value] = id
            @objects << nil
            @queue << value
          end
          { "$ref" => id }
        end

        def object(value)
          where = "object #{@ids[value]}"
          body =
            case value
            when String then { "s" => value.dup }
            when Array then { "a" => value.map { |element| item(element, where) } }
            when Hash
              unless value.default.nil? && value.default_proc.nil? && !value.compare_by_identity?
                raise Error, "#{where}: Hash with a default or compare_by_identity"
              end

              { "h" => value.map { |key, element| [key_item(key, where), item(element, where)] } }
            end
          body["frozen"] = true if value.frozen?
          body
        end

        def key_item(key, where)
          unless Script.hash_key?(key) && (!key.is_a?(String) || key.frozen?)
            raise Error, "#{where}: Hash key is not a scalar or a frozen String"
          end

          item(key, where)
        end

        def range(value, where)
          raise Error, "#{where}: Range subclass" unless value.instance_of?(Range)
          unless [value.begin, value.end].all? { |b| b.nil? || b.is_a?(Integer) }
            raise Error, "#{where}: Range bounds must be Integers or nil"
          end

          { "$r" => [item(value.begin, where), item(value.end, where), value.exclude_end?] }
        end

        def text!(text, where)
          unless text.instance_of?(String) && text.encoding == Encoding::UTF_8 && text.valid_encoding?
            raise Error, "#{where}: String must be valid UTF-8"
          end

          text
        end
      end
      private_constant :Encoder

      # Builds the objects first (empty Arrays and Hashes, whole Strings),
      # then fills them, then freezes what was frozen: cycles need no
      # recursion.
      class Decoder
        def initialize(tree, limits)
          @limits = limits
          raise Error, "the snapshot is not an object" unless tree.is_a?(Hash)
          raise Error, "unknown snapshot format" unless tree["format"] == FORMAT
          unless tree.keys.sort == %w[format functions locals objects]
            raise Error, "the snapshot has missing or unknown members"
          end

          @tree = tree
        end

        def state
          objects = list(@tree["objects"], "objects")
          @shells = objects.each_with_index.map { |entry, id| shell(entry, id) }
          objects.each_with_index { |entry, id| fill(entry, id) }
          locals = {}
          list(@tree["locals"], "locals").each do |pair|
            name, item = pair!(pair, "local")
            raise Error, "a local name must be a String" unless name.is_a?(String)
            raise Error, "duplicate local #{name}" if locals.key?(name)

            locals[name] = item(item)
          end
          objects.each_with_index { |entry, id| @shells[id].freeze if entry["frozen"] == true }
          State.new(locals: locals, functions: functions)
        end

        private

        def list(value, what)
          raise Error, "#{what} must be an Array" unless value.is_a?(Array)

          value
        end

        def pair!(value, what)
          raise Error, "#{what} must be a pair" unless value.is_a?(Array) && value.length == 2

          value
        end

        def shell(entry, id)
          raise Error, "object #{id} is not an object" unless entry.is_a?(Hash)

          kinds = entry.keys - ["frozen"]
          raise Error, "object #{id} must have one kind" unless kinds.length == 1
          raise Error, "object #{id}: frozen must be true when present" if entry.key?("frozen") && entry["frozen"] != true

          case kinds[0]
          when "s"
            text = entry["s"]
            raise Error, "object #{id}: s must be a String" unless text.is_a?(String)

            text.dup
          when "a" then []
          when "h" then {}
          else raise Error, "object #{id}: unknown kind"
          end
        end

        def fill(entry, id)
          shell = @shells[id]
          if entry.key?("a")
            list(entry["a"], "object #{id}").each { |element| shell << item(element) }
          elsif entry.key?("h")
            list(entry["h"], "object #{id}").each do |pair|
              key, element = pair!(pair, "object #{id} pair")
              key = item(key)
              raise Error, "object #{id}: a key is not a scalar" unless Script.hash_key?(key)
              raise Error, "object #{id}: duplicate key" if shell.key?(key)

              shell[key] = item(element)
            end
          end
        end

        def item(tree)
          case tree
          when nil, true, false then tree
          when Integer
            raise Error, "an Integer beyond 2**53 must be tagged" if tree.abs > Value::SAFE_INTEGER

            tree
          when Hash then tag(tree)
          else raise Error, "not an item: #{tree.class}"
          end
        end

        def tag(tree)
          raise Error, "a tag has one member" unless tree.length == 1

          name, body = tree.first
          case name
          when "$ref"
            raise Error, "$ref must name an object" unless body.is_a?(Integer) && body >= 0 && body < @shells.length

            @shells[body]
          when "$i", "$f", "$s"
            begin
              Value.decode(tree)
            rescue Value::Error => e
              raise Error, e.message
            end
          when "$fs"
            raise Error, "$fs must be a String" unless body.is_a?(String)

            -body
          when "$r"
            unless body.is_a?(Array) && body.length == 3 && [true, false].include?(body[2])
              raise Error, "$r must be [first, last, exclude_end]"
            end

            first, last = body[0, 2].map { |b| item(b) }
            raise Error, "$r bounds must be Integers or nil" unless [first, last].all? { |b| b.nil? || b.is_a?(Integer) }

            Range.new(first, last, body[2])
          when "$re" then regexp(body)
          when "$cap"
            source, target = strings!(body, "$cap")
            Cap.new(name: source.freeze, target: target.freeze)
          when "$err"
            class_name, message = strings!(body, "$err")
            ErrorValue.new(class_name: class_name.freeze, message: message.freeze)
          else raise Error, "unknown tag"
          end
        end

        def strings!(body, what)
          raise Error, "#{what} must be two Strings" unless body.is_a?(Array) && body.length == 2 && body.all?(String)

          body
        end

        def regexp(body)
          unless body.is_a?(Array) && body.length == 2 && body[0].is_a?(String) && body[1].is_a?(Integer) &&
                 (body[1] & ~REGEXP_OPTIONS).zero?
            raise Error, "$re must be [source, options]"
          end

          regexp = begin
            Regexp.new(body[0], body[1], timeout: @limits.regexp_timeout)
          rescue RegexpError
            raise Error, "$re is not a valid regular expression"
          end
          raise Error, "$re is not a linear-time regular expression" unless Regexp.linear_time?(regexp)

          regexp.freeze
        end

        def functions
          result = {}
          list(@tree["functions"], "functions").each do |entry|
            unless entry.is_a?(Array) && entry.length == 3 && entry.all?(String)
              raise Error, "a function is [name, signature, source]"
            end
            raise Error, "duplicate function #{entry[0]}" if result.key?(entry[0])

            name, signature, source = entry.map { |text| text.dup.freeze }
            result[name] = Func.new(name: name, signature: signature, source: source)
          end
          result
        end
      end
      private_constant :Decoder
    end
  end
end
