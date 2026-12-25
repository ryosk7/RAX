# frozen_string_literal: true
#
# The guest driver. The host evaluates this file in the project's restricted Ruby::Box and
# calls RWS::Driver.boot and RWS::Driver.handle with JSON strings; each returns a JSON string. It runs each turn of
# the LLM's Ruby in the box's TOPLEVEL_BINDING as turn-NNNN.rb. Everything here runs with the box's rights, not
# the host's: the host trusts none of it (design 2.2), and passes it no object but strings.
#
# The driver defines no top-level locals: they would be the LLM's (design 3).

class Object
  # `edit(path, old, new)`: replaces the one place in the file that is exactly old. The bytes are taken as they are, so
  # any encoding and line ending stays, and a backslash in new means itself.
  private def edit(path, old, new)
    text = File.binread(path)
    at = text.index(old.b)
    problem = if old.empty? then "the text to replace is empty"
              elsif at.nil? then "#{path} does not contain the text to replace"
              elsif text.index(old.b, at + 1) then "#{path} contains the text to replace more than once: add lines around it"
              end
    raise ArgumentError, problem, caller_locations(1) if problem

    was = text.dup
    text[at, old.bytesize] = new.b
    File.binwrite(path, text)
    RWS::Driver.edited(path, was, text)
    nil
  end
end

module RWS
  # Raised in the main thread when a turn passes its soft wall clock. An Exception, not a
  # StandardError, so that a plain `rescue` in the LLM's code does not swallow it.
  class TurnTimeout < Exception; end # rubocop:disable Lint/InheritException

  module Driver
    # Methods captured at boot and called with bind_call, so that the LLM's monkey patches do not change the
    # driver's own I/O, dumping and reflection.
    M = {
      load: Kernel.instance_method(:load),
      flush: IO.instance_method(:flush),
      klass: Kernel.instance_method(:class),
      is_a: Kernel.instance_method(:is_a?),
      equal: BasicObject.instance_method(:equal?),
      inspect: Kernel.instance_method(:inspect),
      ivars: Kernel.instance_method(:instance_variables),
      ivar_get: Kernel.instance_method(:instance_variable_get),
      ivar_set: Kernel.instance_method(:instance_variable_set),
      ivar_remove: Kernel.instance_method(:remove_instance_variable),
      mod_name: Module.instance_method(:name),
      constants: Module.instance_method(:constants),
      const_get: Module.instance_method(:const_get),
      const_defined: Module.instance_method(:const_defined?),
      const_remove: Module.instance_method(:remove_const),
      const_location: Module.instance_method(:const_source_location),
      instance_method: Module.instance_method(:instance_method),
      private_methods: Module.instance_method(:private_instance_methods),
      public_methods: Module.instance_method(:public_instance_methods),
      protected_methods: Module.instance_method(:protected_instance_methods),
      um_location: UnboundMethod.instance_method(:source_location),
      um_arity: UnboundMethod.instance_method(:arity),
      um_owner: UnboundMethod.instance_method(:owner),
      local_variables: Binding.instance_method(:local_variables),
      local_get: Binding.instance_method(:local_variable_get),
      local_set: Binding.instance_method(:local_variable_set),
      eval: Binding.instance_method(:eval),
      array_size: Array.instance_method(:size),
      hash_size: Hash.instance_method(:size),
      string_bytesize: String.instance_method(:bytesize),
      backtrace_locations: Exception.instance_method(:backtrace_locations),
    }.freeze
    WATCH_WRITES = ObjectSpace.method(:watch_writes)
    TURN_FILE = /\Aturn-(\d{4,})\.rb\z/
    MAIN = TOPLEVEL_BINDING.receiver
    # The driver's mutable state; the module itself is frozen after boot.
    S = Struct.new(:warnings, :recording, :baseline, :files, :edits, :sources, :shapes, :records, :naming, :packs, :next_pack, :whole, :mixed, :unsaved, :globals, :loaded, :access, :recent, :forms).new
    BIND = TOPLEVEL_BINDING

    def self.call(name, receiver, *args, **kw, &blk) = M.fetch(name).bind_call(receiver, *args, **kw, &blk)

    # ---------------------------------------------------------------- boot

    def self.boot(project)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      %w[json set date time pp stringio strscan digest pathname did_you_mean box/image].each { require _1 } # Guest::BOOT_LIBS
      const_set(:JSON_GENERATE, JSON.method(:generate))
      const_set(:JSON_PARSE, JSON.method(:parse))
      const_set(:Dumper, dumper)
      const_set(:DUMP, Marshal.method(:dump))
      const_set(:LOAD, Marshal.method(:load))
      const_set(:IMAGE_LOAD, ::Ruby::Box::Image.method(:load))
      const_set(:IMAGE_MARK, ::Ruby::Box::Image.method(:mark))
      ::Object.const_set(:PROJECT, Pathname.new(project).freeze)
      S.warnings = nil
      S.recording = nil
      S.sources = {}
      S.shapes = {}
      S.records = {}
      S.packs = []
      S.next_pack = 1
      S.whole = false
      S.mixed = {}
      S.unsaved = []
      S.access = {}
      S.loaded = {}
      S.recent = []
      S.forms = {}
      install_warning_capture
      install_file_watch
      install_definition_hooks
      # Loaded here: the first error would load them as the turn's own. error_highlight's own formatter asks for the
      # terminal's width through io/console, which the box does not load, and the error's message was lost; the host
      # draws the line and the carets, so its part is empty.
      require "error_highlight"
      ErrorHighlight.formatter = Module.new { def self.message_for(_spot) = "" }
      ArgumentError.new.detailed_message
      # pp asks for the width in the same way: here it is the one pp takes without a terminal.
      PP.singleton_class.prepend(Module.new { def width_for(_out) = 79 })
      Digest::SHA256 # autoloaded: `edited` would load it as the turn's own
      S.baseline = call(:constants, ::Object, false).to_h { [_1, true] }
      S.globals = global_variables.to_h { [_1, true] }
      IMAGE_MARK.call # what the driver made is not the session's, and is not in its image
      # The LLM's code cannot redefine the driver: a patch would be kept in the session's image, loaded on every
      # restore, and would break every later guest of the session (design 5 T7).
      [self, singleton_class, Limited, Limited::Full, Dumper, Pack].each(&:freeze)
      JSON_GENERATE.call("t" => "boot", "ruby" => RUBY_VERSION, "platform" => RUBY_PLATFORM,
                         "boot_ms" => elapsed_ms(started), "locals" => [])
    end

    def self.install_warning_capture
      Warning.singleton_class.prepend(Module.new do
        define_method(:warn) do |message, category: nil, **|
          list = S.warnings
          list ? (list << message.to_s if list.size < 100) : super(message, category: category)
          nil
        end
      end)
    end

    # Which files the turn reads and writes, for S.sources.
    def self.install_file_watch
      driver = self
      File.singleton_class.prepend(Module.new do
        %i[read binread readlines foreach].each do |name|
          define_method(name) do |path, *args, **opts, &block|
            driver.file(path, :read)
            super(path, *args, **opts, &block)
          end
        end
        %i[write binwrite].each do |name|
          define_method(name) do |path, *args, **opts, &block|
            driver.file(path, :written)
            super(path, *args, **opts, &block)
          end
        end
        %i[open new].each do |name|
          define_method(name) do |path, *args, **opts, &block|
            mode = args.first || opts[:mode]
            driver.file(path, mode.nil? || (mode.is_a?(String) && mode.match?(/\Ar[^+]*\z/)) ? :read : :written)
            super(path, *args, **opts, &block)
          end
        end
      end)
    end

    MAX_FILES = 1000

    def self.file(path, how)
      files = S.files
      return unless files && files.size < MAX_FILES && (path.is_a?(String) || path.is_a?(Pathname))

      path = File.expand_path(path)
      files[path] = how unless files[path] == :written
    rescue ArgumentError, SystemCallError # not a name: the call itself says so
      nil
    end

    # What `edit` did to a file in this turn, as digests of its bytes before the first edit and after the last.
    def self.edited(path, before, after)
      return unless S.edits

      path = File.expand_path(path).delete_prefix("#{PROJECT}/")
      was, now = [before, after].map { Digest::SHA256.hexdigest(_1) }
      from, to = S.edits[path]
      S.edits[path] = [from && to == was ? from : was, now]
    rescue ArgumentError # a name that expand_path does not take: the lines are shown
      nil
    end

    # method_added, singleton_method_added and const_added, prepended to Module, see every definition made
    # with def, define_method or eval; the before/after diffs catch what an LLM-defined hook hides.
    def self.install_definition_hooks
      driver = self
      hooks = Module.new do
        define_method(:method_added) do |name|
          driver.note(:method, self, name)
          super(name)
        end
        define_method(:singleton_method_added) do |name|
          driver.note(:singleton_method, self, name)
          super(name)
        end
        define_method(:const_added) do |name|
          driver.note(:const, self, name)
          super(name)
        end
      end
      ::Module.prepend(hooks)
    end

    def self.note(kind, mod, name)
      list = S.recording
      list << [kind, mod, name] if list && list.size < 10_000
    end

    # The full path of a file right in .rws, or nil. `load ".rws/x.rb"` leaves the name as it was written.
    def self.knowledge_file(path)
      path = File.expand_path(path, PROJECT.to_s) if path
      path if path && File.dirname(path) == "#{PROJECT}/.rws" && File.file?(path)
    end

    # ---------------------------------------------------------------- the session's names

    def self.locals = call(:local_variables, BIND) - [:_]

    def self.value_constants
      call(:constants, ::Object, false).filter_map do |name|
        next if S.baseline.key?(name)
        next unless call(:const_defined, ::Object, name, false)

        value = call(:const_get, ::Object, name, false)
        next if call(:is_a, value, ::Module)

        name
      end
    end

    # { :$name => value } of the global variables the session's code made. One that is nil is as good as not there: Ruby
    # lists every global that any code names. By name: the order Ruby lists them in differs from run to run.
    def self.globals
      made = global_variables.reject { S.globals.key?(_1) || !_1.match?(/\A\$[[:alpha:]_]\w*\z/) }
      made.sort.to_h { [_1, access(_1)[0].call] }.compact
    end

    # Whether a constant or global still has the value a .rws file gave it: that file is loaded again in every guest.
    def self.loaded?(key, value) = S.loaded.key?(key) && call(:equal, S.loaded[key], value)

    def self.own_globals = globals.reject { |name, value| loaded?("global:#{name}", value) }

    # What reads and what sets a global variable.
    def self.access(name) = S.access[name.to_s] ||= call(:eval, BIND, "[-> { #{name} }, ->(v) { #{name} = v }]", "(rws)", 1)

    # [key, value] for every name a snapshot keeps: locals, main's ivars, globals, top-level value constants.
    def self.named_values
      call(:local_variables, BIND).reject { _1 == :_ }.map { ["local:#{_1}", call(:local_get, BIND, _1)] } +
        call(:ivars, MAIN).map { ["ivar:#{_1}", call(:ivar_get, MAIN, _1)] } +
        globals.map { |name, value| ["global:#{name}", value] } +
        value_constants.map { ["const:#{_1}", call(:const_get, ::Object, _1, false)] }
    end

    def self.object_methods
      (call(:private_methods, ::Object, false) + call(:public_methods, ::Object, false) +
        call(:protected_methods, ::Object, false)).uniq
    end

    def self.turn_location(loc)
      return nil unless loc.is_a?(Array) && loc[0].is_a?(String)

      m = TURN_FILE.match(loc[0])
      m && "#{loc[0]}:#{loc[1]}"
    end

    def self.method_info(mod, name, singleton: false)
      target = singleton ? mod.singleton_class : mod
      um = call(:instance_method, target, name)
      owner = mod.equal?(::Object) && !singleton ? "Object" : (call(:mod_name, mod) || "(anonymous)")
      sep = singleton ? "." : "#"
      { "name" => "#{owner}#{sep}#{name}", "arity" => call(:um_arity, um),
        "at" => turn_location(call(:um_location, um)) }
    rescue NameError, TypeError
      nil
    end

    def self.module_info(mod, label)
      kind = call(:is_a, mod, ::Class) ? "class" : "module"
      { "name" => label, "kind" => kind }
    end

    # Size words for the observation: "Array, 120 items", "String, 4.2 KB".
    def self.describe(value)
      klass = call(:klass, value)
      name = call(:mod_name, klass) || "(anonymous class)"
      size =
        if call(:is_a, value, ::Array) then count(call(:array_size, value), "item")
        elsif call(:is_a, value, ::Hash) then count(call(:hash_size, value), "entry", "entries")
        elsif call(:is_a, value, ::String) then bytes_words(call(:string_bytesize, value))
        end
      { "class" => name, "size" => size }
    rescue Exception # rubocop:disable Lint/RescueException
      { "class" => "(unknown)", "size" => nil }
    end

    def self.count(n, one, many = "#{one}s") = "#{n} #{n == 1 ? one : many}"

    def self.bytes_words(n)
      return "#{n} B" if n < 1024
      return format("%.1f KB", n / 1024.0) if n < 1024 * 1024

      format("%.1f MB", n / 1024.0 / 1024.0)
    end

    # ---------------------------------------------------------------- the shape of a value

    SHAPE_FROM = 20 # fewer elements are quickly printed
    SHAPE_LOOKS = 1000 # at most this many elements are looked at, spread evenly
    SHAPE_CHARS = 400

    # What a large Array or Hash holds, in a line that reads like the Ruby for it: the keys as they are written, the
    # classes with an example or how far they reach, the few values a string takes, and what only some elements have.
    def self.shape(value)
      size = value.size
      return nil if size < SHAPE_FROM

      list = value.class.equal?(Hash) ? evenly(value.keys).then { |keys| [{ keys: keys, values: keys.map { |k| value[k] } }] } : evenly(value)
      text = value.class.equal?(Hash) ? "{#{kinds(list[0][:keys])} => #{kinds(list[0][:values])}}" : "[#{kinds(list)}, ...]"
      text = "#{text[0, SHAPE_CHARS]}..." if text.size > SHAPE_CHARS
      size > SHAPE_LOOKS ? "#{text} (from #{SHAPE_LOOKS} of #{size})" : text
    end

    # One of each stretch, not always at the same place in it: of data that alternates, every sixth is always the same.
    def self.evenly(list, most = SHAPE_LOOKS)
      return list if list.size <= most

      random = Random.new(1)
      Array.new(most) { |i| list[(i + random.rand) * list.size / most] }
    end

    def self.kinds(list, depth = 0)
      groups = list.group_by do |v|
        case v
        when nil then :nil
        when true, false then :bool
        when Integer, Float, String, Symbol, Time, Array, Hash then v.class
        else call(:klass, v)
        end
      end
      texts = groups.sort_by { |_, vs| -vs.size }.first(4).map do |kind, vs|
        text = kind_text(kind, vs, depth)
        groups.size > 1 ? "#{text} #{percent(vs.size, list.size)}" : text
      end
      texts.join(" | ")
    end

    def self.percent(part, all) = "in #{(100.0 * part / all).round.clamp(1, 99)}%"

    def self.kind_text(kind, list, depth)
      if kind == :nil then "nil"
      elsif kind == :bool then list.uniq.size == 1 ? list[0].to_s : "true/false"
      elsif [Integer, Float, Time].include?(kind)
        low, high = (list.grep_v(Float).empty? ? list.reject(&:nan?) : list).minmax
        return kind.to_s if low.nil? # nothing but NaN

        low == high ? "#{kind} #{low.inspect}" : "#{kind} #{low.inspect}..#{high.inspect}"
      elsif [String, Symbol].include?(kind)
        few = list.uniq
        if few.size <= 6 && few.size * 2 <= list.size && few.all? { _1.size <= 24 } then few.sort.map(&:inspect).join("/")
        else "#{kind} #{list[0][0, 40].inspect}"
        end
      elsif depth >= 3 then call(:mod_name, kind).to_s
      elsif kind == Array then array_text(list, depth)
      elsif kind == Hash then hash_text(list, depth)
      else call(:mod_name, kind) || "(anonymous class)"
      end
    end

    def self.array_text(list, depth)
      sizes = list.map(&:size).minmax
      return "[]" if sizes == [0, 0]
      # As many elements in each: a row, whose columns are told apart, unless it is a list of records.
      if sizes[0] == sizes[1] && sizes[0] <= 6 && (sizes[0] == 1 || !list.all? { |a| a.all?(Hash) || a.all?(Array) })
        return "[#{Array.new(sizes[0]) { |i| kinds(list.map { _1[i] }, depth + 1) }.join(', ')}]"
      end

      "[#{kinds(evenly(list.flat_map { evenly(_1, 20) }), depth + 1)}, ...] of #{sizes.uniq.join('..')}"
    end

    # Hashes with the same few keys are records, and each key is named; others are tables.
    def self.hash_text(list, depth)
      keys = list.flat_map { |h| h.size > 24 ? (break nil) : h.keys }
      names = keys&.uniq
      return "{}" if names && names.empty?

      if names && names.size <= 24 && names.all? { _1.is_a?(String) || _1.is_a?(Symbol) } && keys.size * 3 >= names.size * list.size
        # The fields of a record are said once: later values that hold the same ones name the value they were said of.
        said = S.records[names.sort_by(&:to_s)] ||= S.naming
        return "{#{names.first(2).map(&:inspect).join(', ')}, ... as in #{said}}" if names.size > 3 && said != S.naming

        fields = names.map do |k|
          with = list.select { _1.key?(k) }
          some = with.size < list.size ? " #{percent(with.size, list.size)}" : ""
          "#{k.is_a?(Symbol) ? "#{k.inspect.delete_prefix(':')}:" : "#{k.inspect} =>"} #{kinds(with.map { _1[k] }, depth + 1)}#{some}"
        end
        return "{#{fields.join(', ')}}"
      end
      pairs = evenly(list.flat_map { |h| h.first(20) })
      "{#{kinds(pairs.map(&:first), depth + 1)} => #{kinds(pairs.map(&:last), depth + 1)}}"
    end

    # [names, shape] of the values a turn assigned; a shape said before in this guest is "like" the name it was said of.
    def self.shapes(assigned)
      found = {}
      assigned.each do |name, value|
        next unless [Array, Hash].include?(call(:klass, value))

        S.naming = name
        text = shape(value) and (found[text] ||= []) << name
      rescue RWS::TurnTimeout
        raise
      rescue Exception # rubocop:disable Lint/RescueException
        next
      end
      found.map do |text, names|
        key = text.sub(/ \(from \d+ of \d+\)\z/, "")
        said = S.shapes[key]
        S.shapes[key] ||= names[0]
        { "names" => names, "text" => said ? "like #{said}" : text }
      end
    end

    FORMS = 6

    # For the next session's start: the shapes of the large values that were set last, { name => shape }, the latest
    # first. Each stands on its own or names another of them.
    def self.note_forms(changes, state)
      names = %w[assigned changed].flat_map { |key| changes[key].map { _1["name"] } }
      return if names.empty? && changes["removed"].empty?

      waiting = S.packs.reject(&:values).flat_map { |p| p.names.keys.map { _1.split(":", 2)[1] } }
      values = state.values_at(:locals, :ivars, :globals, :consts).reduce({}) { |all, space| all.merge(space.transform_keys(&:to_s)) }
      S.recent = (S.recent - names - changes["removed"]) + names
      said = S.records
      S.records = {}
      forms = {}
      S.recent.reverse_each do |name|
        break if forms.size == FORMS

        S.naming = name
        text = if waiting.include?(name) then S.forms[name]
               elsif [Array, Hash].include?(call(:klass, values[name])) then shape(values[name])
               end
        forms[name] = text if text
      rescue RWS::TurnTimeout
        raise
      rescue Exception # rubocop:disable Lint/RescueException
        next
      end
      S.forms = forms
    ensure
      S.records = said if said
    end

    # ---------------------------------------------------------------- where values came from

    # A turn's values came from the files it read and from those of the session's values it read. S.sources:
    # name => { path => [size, mtime in ns] }.
    def self.note_sources(names, read, files)
      return if names.empty?

      from = files.select { |_, how| how == :read }.keys.first(MAX_FILES).filter_map { |path| (at = stamp(path)) && [path, at] }.to_h
      read.each { |name| from = (S.sources[name] || {}).merge(from) }
      written = files.select { |_, how| how == :written }
      from = from.reject { |path, _| written.key?(path) }.first(MAX_FILES).to_h
      names.each { |name| from.empty? ? S.sources.delete(name) : S.sources[name] = from }
    end

    def self.stamp(path)
      stat = File.stat(path)
      [stat.size, (stat.mtime.to_i * 1_000_000_000) + stat.mtime.nsec] if stat.file?
    rescue SystemCallError, ArgumentError, SecurityError, IOError # a name with a null byte, a path out of reach
      nil
    end

    # Of the names a turn is about to read, those with a file that changed since.
    def self.stale(names)
      checked = Hash.new { |h, path| h[path] = [stamp(path)] }
      names.filter_map do |name|
        changed = (S.sources[name] || {}).filter_map { |path, was| path unless checked[path][0] == was }
        { "name" => name, "files" => changed.first(3).map { _1.delete_prefix("#{PROJECT}/") }, "more" => [changed.size - 3, 0].max } unless changed.empty?
      end
    end

    # Everything the session holds, for the index and the SessionStart summary.
    def self.inventory
      waiting = S.packs.reject(&:values).flat_map { |p| p.names.map { |key, _| [key, p.about[key]] } }.to_h
      values = named_values.reject { |key, _| waiting.key?(key) }.map do |key, value|
        { "name" => key.split(":", 2)[1] }.merge(describe(value))
      end
      values += waiting.map { |key, about| { "name" => key.split(":", 2)[1] }.merge(about) }
      methods = object_methods.filter_map do |name|
        info = method_info(::Object, name)
        info if info && info["at"]
      end
      modules = call(:constants, ::Object, false).filter_map do |name|
        next if S.baseline.key?(name)
        next unless call(:const_defined, ::Object, name, false)

        value = call(:const_get, ::Object, name, false)
        next unless call(:is_a, value, ::Module)

        at = turn_location(call(:const_location, ::Object, name))
        module_info(value, name.to_s).merge("at" => at)
      end
      { "values" => values, "methods" => methods, "modules" => modules, "shapes" => S.forms.map { |name, text| { "name" => name, "text" => text } } }
    end

    # ---------------------------------------------------------------- a turn

    def self.state
      {
        locals: call(:local_variables, BIND).to_h { [_1, call(:local_get, BIND, _1)] },
        ivars: call(:ivars, MAIN).to_h { [_1, call(:ivar_get, MAIN, _1)] },
        globals: globals,
        consts: call(:constants, ::Object, false).reject { S.baseline.key?(_1) }.to_h { [_1, call(:const_get, ::Object, _1, false)] },
        methods: object_methods.to_h { [_1, true] },
      }
    end

    def self.changes(before, after, events, written = [])
      defined = []
      seen = {}
      events.each do |kind, mod, name|
        key = [kind, mod.__id__, name]
        next if seen[key]

        seen[key] = true
        case kind
        when :method then (i = method_info(mod, name)) && i["at"] && defined << i
        when :singleton_method then (i = method_info(mod, name, singleton: true)) && i["at"] && defined << i
        when :const
          next unless call(:const_defined, mod, name, false)

          value = call(:const_get, mod, name, false)
          next unless call(:is_a, value, ::Module)

          label = mod.equal?(::Object) ? name.to_s : "#{call(:mod_name, mod) || '(anonymous)'}::#{name}"
          defined << module_info(value, label)
        end
      end
      # The diffs: what the hooks may have missed.
      (after[:methods].keys - before[:methods].keys).each do |name|
        next if seen[[:method, ::Object.__id__, name]]

        (i = method_info(::Object, name)) && defined << i
      end
      (after[:consts].keys - before[:consts].keys).each do |name|
        value = after[:consts][name]
        next unless call(:is_a, value, ::Module)
        next if seen[[:const, ::Object.__id__, name]]

        defined << module_info(value, name.to_s)
      end

      assigned = []
      values = {}
      removed = []
      %i[locals ivars globals consts].each do |space|
        b = before[space]
        a = after[space]
        a.each do |name, value|
          next if name == :_
          next if space == :consts && (call(:is_a, value, ::Module) || S.baseline.key?(name))
          next if b.key?(name) && call(:equal, b[name], value)

          assigned << { "name" => name.to_s }.merge(describe(value))
          values[name.to_s] = value
        end
        (b.keys - a.keys).each { removed << _1.to_s }
      end
      changed = written.filter_map do |space, name|
        value = after[space][name]
        { "name" => name.to_s }.merge(describe(value)) if after[space].key?(name) && call(:equal, before[space][name], value)
      end
      { "defined" => defined.uniq, "assigned" => assigned, "changed" => changed, "removed" => removed,
        "shapes" => shapes(assigned.map { |a| [a["name"], values[a["name"]]] }) }
    end

    # Renders the value with PP.singleline_pp into a buffer that stops at the limit, so a huge value is never
    # fully rendered.
    class Limited
      class Full < StandardError; end

      attr_reader :text

      def initialize(limit)
        @limit = limit
        @text = +""
      end

      def <<(str)
        s = str.to_s
        room = @limit - @text.size
        if s.size > room
          @text << s[0, room]
          raise Full
        end
        @text << s
        self
      end
    end

    def self.render(value, limit)
      buf = Limited.new(limit)
      truncated = false
      begin
        PP.singleline_pp(value, buf)
      rescue Limited::Full
        truncated = true
      end
      { "text" => buf.text, "truncated" => truncated }.merge(describe(value))
    rescue RWS::TurnTimeout
      raise
    rescue Exception => e # rubocop:disable Lint/RescueException
      { "text" => "(the value's inspect raised #{call(:mod_name, call(:klass, e))})", "truncated" => false }
        .merge(describe(value))
    end

    def self.error_info(e)
      locs = call(:backtrace_locations, e) || []
      frames = []
      innermost_turn = nil
      locs.each_with_index do |loc, i|
        path = loc.path.to_s
        if TURN_FILE.match?(path)
          innermost_turn ||= loc
          frames << "#{path}:#{loc.lineno}:in '#{loc.label}'"
        elsif i.zero?
          frames << "#{path}:#{loc.lineno}:in '#{loc.label}'"
        end
        break if frames.size >= 30
      end
      node_id = innermost_turn && begin
        RubyVM::AbstractSyntaxTree.node_id_for_backtrace_location(innermost_turn)
      rescue StandardError
        nil
      end
      message = begin
        e.detailed_message(highlight: false).to_s
      rescue Exception # rubocop:disable Lint/RescueException
        "(the error's message raised)"
      end
      {
        "class" => call(:mod_name, call(:klass, e)) || "(anonymous)", "message" => message[0, 20_000],
        "frames" => frames, "node_id" => node_id,
        "turn" => innermost_turn && TURN_FILE.match(innermost_turn.path)[1].to_i,
        "line" => innermost_turn&.lineno,
      }
    end

    # Runs a block with RWS::TurnTimeout raised in this thread after ms. The interrupt is only delivered inside
    # the block; one that arrives after the block has ended is consumed, never left for the next turn.
    def self.with_soft_clock(ms)
      main = Thread.current
      timer = Thread.new do
        sleep(ms / 1000.0)
        main.raise(RWS::TurnTimeout, "the turn passed its soft time budget of #{ms} ms")
      end
      Thread.handle_interrupt(RWS::TurnTimeout => :immediate) { yield }
    ensure
      timer&.kill
      timer&.join
      begin
        Thread.handle_interrupt(RWS::TurnTimeout => :immediate) { nil } if Thread.pending_interrupt?
      rescue RWS::TurnTimeout
        nil
      end
    end

    def self.flush_output
      [$stdout, $stderr, STDOUT, STDERR].uniq.each do |io|
        call(:flush, io)
      rescue Exception # rubocop:disable Lint/RescueException
        nil
      end
    end

    # ---------------------------------------------------------------- packs: large plain data, saved beside the image

    # Arrays and Hashes of nothing but plain data are kept out of the box image when they are large: Marshal reads them
    # back faster, a pack that did not change is not written again, and a new guest loads one only when a turn names it.
    # Values that share an object are in one pack, so that they still share it afterwards.
    #   names   { "local:rows" => index of its value }
    #   bytes   Marshal of [values, their frozen objects]
    #   about   { key => describe(value) }
    #   values  the values, nil while the pack is not loaded
    #   seen    every object in them that can change, by identity; nil until it is needed
    #   times   whether there is a Time, which can change unseen (Time#utc)
    #   sent    whether the host has the bytes
    Pack = Struct.new(:id, :names, :bytes, :about, :values, :seen, :times, :sent)
    PACK_FROM = 5000 # objects; less is quick in the image

    # A value of the image shares an object with a pack.
    class Shared < StandardError
      attr_reader :pack

      def initialize(pack)
        @pack = pack
        super("shared")
      end
    end

    # The image has no global variables: they are kept in it as instance variables of main with this prefix.
    GLOBAL = "@__rws_global_"

    # The image's dumper, without the names that are elsewhere, and raising Shared for an object of a pack.
    def self.dumper
      Class.new(::Ruby::Box::Image::Dumper) do
        def initialize(binding, limit, skip, packs)
          super(binding, limit)
          @skip = skip
          @packs = packs.map { [_1, _1.seen] }
          @spaces = %w[local ivar]
        end

        def procs? = @nodes.any? { _1.is_a?(Array) && _1[0] == :proc }

        private

        # The locals come first, then main's instance variables, then those of modules (with a prefix).
        def roots(hash, prefix = "")
          space = prefix.empty? && @spaces.shift
          hash = hash.merge(Driver.own_globals.reject { |name, _| @skip.key?("global:#{name}") }.transform_keys { :"#{GLOBAL}#{_1[1..]}" }) if space == "ivar"
          space ? super(hash.reject { |name, _| @skip.key?("#{space}:#{name}") }, prefix) : super
        end

        # Constants of the top level are named here as they are; no local, instance variable or global is.
        def guard(what) = @skip.key?("const:#{what}") ? nil : super

        # What a .rws file defines at the top level is the file's, also when a turn loaded it: a guest loads the files
        # before the session, whose older methods would hide those of a file that changed since.
        def methods_of(mod, own)
          list = super
          return list unless mod.equal?(::Object)

          list.reject { |m| Driver.knowledge_file(Driver.call(:um_location, Driver.call(:instance_method, mod, m["name"]))&.first) }
        end

        def enc(value)
          check(value) if String === value && !value.frozen?
          super
        end

        def add(value, node)
          check(value)
          super
        end

        def check(value)
          @packs.each { |pack, seen| raise Shared, pack if seen.key?(value) }
        end
      end
    end

    # What the values are made of: [objects that can change, frozen objects, whether there is a Time], or nil when it is
    # not all plain data.
    def self.walk(values)
      seen = {}.compare_by_identity
      frozen = {}.compare_by_identity
      times = false
      stack = values.dup
      until stack.empty?
        v = stack.pop
        case v
        when Integer, Float, Symbol, nil, true, false then next
        when String
          next if seen.key?(v) || frozen.key?(v)
          return nil unless v.class.equal?(String) && v.instance_variables.empty?

          (v.frozen? ? frozen : seen)[v] = true
        when Array, Hash, Time
          next if seen.key?(v)
          return nil unless [Array, Hash, Time].include?(v.class) && v.instance_variables.empty?

          seen[v] = true
          frozen[v] = true if v.frozen?
          if Array === v then stack.concat(v)
          elsif Hash === v
            return nil if v.default_proc || v.compare_by_identity?

            stack << v.default if v.default
            v.each_pair do |k, x|
              stack << k unless String === k && k.frozen? && k.instance_variables.empty?
              stack << x
            end
          else times = true
          end
        else return nil
        end
      end
      [seen, frozen, times]
    end

    def self.seen(pack) = pack.seen ||= walk(pack.values)[0]

    # Sorts the session's values into packs, writing only those that changed. written: the names whose value the turn
    # changed in place; touched: whether it could reach a value at all. Returns the packs, or the ones there were.
    def self.pack(room, written, touched)
      waiting, live = S.packs.partition { _1.values.nil? }
      roots = plain_roots.reject { |key, _| waiting.any? { |p| p.names.key?(key) } }
      kept = live.select do |p|
        p.names.keys.none? { written.include?(_1) } && !(p.times && touched) &&
          p.values.each_with_index.all? { |v, i| p.names.any? { |key, at| at == i && roots.key?(key) && v.equal?(roots[key]) } }
      end
      kept.each { |p| p.names = roots.filter_map { |key, v| (i = p.values.index { _1.equal?(v) }) && [key, i] }.to_h }
      new = roots.reject { |key, v| kept.any? { _1.names.key?(key) } || S.mixed[key].equal?(v) }
      made = new.empty? ? kept : join(kept, new)
      made.each { |p| p.about = p.names.to_h { |key, i| [key, describe(p.values[i])] } }
      made.sum { _1.bytes.bytesize } + waiting.sum { _1.bytes.bytesize } > room ? waiting : waiting + made
    end

    def self.plain_roots
      locals = call(:local_variables, BIND).reject { _1 == :_ }.map { ["local:#{_1}", call(:local_get, BIND, _1)] }
      ivars = call(:ivars, MAIN).map { ["ivar:#{_1}", call(:ivar_get, MAIN, _1)] }
      consts = value_constants.map { ["const:#{_1}", call(:const_get, ::Object, _1, false)] }.reject { |key, v| loaded?(key, v) }
      (locals + ivars + own_globals.map { |name, value| ["global:#{name}", value] } + consts)
        .select { |_, v| [Array, Hash].include?(call(:klass, v)) }.to_h
    end

    # The packs with new among them: a new value that is large, or that shares an object with a pack or a large value,
    # goes into one new pack with all it shares with. Small ones that share with none stay in the image.
    def self.join(kept, new)
      walked = new.filter_map { |key, v| (w = walk([v])) && [key, w] }.to_h
      in_pack = ->(w) { kept.select { |p| w[0].each_key.any? { |o| seen(p).key?(o) } } }
      with = walked.to_h { |key, w| [key, in_pack.(w)] }
      go = walked.keys.select { walked[_1][0].size + walked[_1][1].size >= PACK_FROM || !with[_1].empty? }
      return kept if go.empty?

      merged = go.flat_map { with[_1] }.uniq(&:id)
      all = {}.compare_by_identity
      [*go.map { walked[_1][0] }, *merged.map { seen(_1) }].each { all.update(_1) }
      while (more = (walked.keys - go).find { |key| walked[key][0].each_key.any? { all.key?(_1) } })
        go << more
        all.update(walked[more][0])
      end
      names = merged.flat_map { |p| p.names.map { |key, i| [key, p.values[i]] } }.to_h.merge(go.to_h { [_1, new[_1]] })
      values = names.values.uniq(&:__id__)
      _, frozen, times = walk(values)
      bytes = DUMP.call([values, frozen.keys])
      made = Pack.new(id: 0, names: names.transform_values { |v| values.index { _1.equal?(v) } }, bytes: bytes, values: values,
                      seen: all, times: times, sent: false)
      made.id = S.next_pack
      S.next_pack += 1
      kept.reject { |p| merged.any? { _1.equal?(p) } } << made
    rescue TypeError # an object with singleton methods, say: the image says what it cannot keep
      kept
    end

    # Loads the waiting packs that hold one of the names, or all of them. Those of ivars, globals and constants
    # always: any method may use one.
    def self.unpack(names, all)
      S.packs.each do |p|
        next if p.values || !(all || S.whole || p.names.keys.any? { |key| !key.start_with?("local:") || names.include?(key.split(":", 2)[1]) })

        values, frozen = LOAD.call(p.bytes)
        frozen.each(&:freeze)
        p.names.each do |key, i|
          space, name = key.split(":", 2)
          case space
          when "local" then call(:local_set, BIND, name, values[i])
          when "ivar" then call(:ivar_set, MAIN, name, values[i])
          when "const" # set by code at a turn's place: only what the session's code set is in its image
            call(:const_remove, ::Object, name) if call(:const_defined, ::Object, name, false)
            call(:eval, BIND, "->(v) { ::#{name} = v }", "turn-0000.rb", 1).call(values[i])
          else access(name)[1].call(values[i])
          end
        end
        p.values = values
      end
    end

    # The session as a box image (B7) and packs: locals, main's ivars, and the classes, modules, methods, constants and
    # values the session's code made, procs included. What it cannot keep, or what passes the cap, is a loss.
    def self.snapshot(cap, written, touched)
      packs = pack(cap, written, touched)
      begin
        packs.each { seen(_1) if _1.values } if packs.any?(&:values) && holds_objects?(packs)
        skip = packs.flat_map { _1.names.keys }.to_h { [_1, true] }
        # `_` is not there yet when the session's first turn failed.
        last = call(:local_get, BIND, :_) if call(:local_variables, BIND).include?(:_)
        skip["local:_"] = true if packs.any?(&:values) && !small?(last)
        dumper = Dumper.new(BIND, cap - packs.sum { _1.bytes.bytesize }, skip, packs.select(&:seen))
        bytes, losses = dumper.dump
      rescue Shared => e # what is not plain data holds an object of a pack: its values are kept in the image, with that
        e.pack.names.each { |key, i| S.mixed[key] = e.pack.values[i] }
        packs = packs.reject { _1.equal?(e.pack) }
        retry
      end
      S.packs = packs
      S.unsaved = [] # until here a timeout leaves the packs as they were, and what was written since is still named
      S.whole ||= dumper.procs? # a proc may use a local that the turn's code does not name
      [bytes, losses.filter_map { |name, reason| { "name" => name.sub(/\A#{GLOBAL}/o, "$"), "reason" => reason[0, 300] } unless name == "_" }]
    end

    def self.small?(value)
      case value
      when Integer, Float, Symbol, nil, true, false then true
      else false
      end
    end

    # Whether anything outside the packs could hold an object of one: false for a session of numbers and names only.
    def self.holds_objects?(packs)
      packed = packs.flat_map { _1.names.keys }
      own = call(:constants, ::Object, false).reject { S.baseline.key?(_1) || packed.include?("const:#{_1}") }
      return true if !own.empty? || object_methods.any? { method_info(::Object, _1)&.fetch("at") }

      keys = packs.flat_map { _1.names.keys } << "local:_"
      named_values.any? { |key, v| !keys.include?(key) && !small?(v) && !(call(:klass, v).equal?(String) && v.frozen?) }
    end

    # What the host keeps for the driver with the image, and gives back to restore: JSON.
    def self.notes
      packs = S.packs.map { { "id" => _1.id, "names" => _1.names, "about" => _1.about, "times" => _1.times } }
      JSON_GENERATE.call("packs" => packs, "next" => S.next_pack, "whole" => S.whole, "sources" => S.sources,
                         "recent" => S.recent, "forms" => S.forms)
    end

    def self.run(frame)
      turn = Integer(frame.fetch("turn"))
      code = String(frame.fetch("code"))
      soft = Integer(frame.fetch("soft_ms"))
      file = format("turn-%04d.rb", turn)
      status = "ok"
      value = nil
      error = nil
      files = nil
      events = []
      S.warnings = []
      names = frame["names"].is_a?(Hash) ? frame["names"] : { "used" => [], "read" => [], "all" => true }
      S.whole ||= code.include?("TOPLEVEL_BINDING") # a method of it may use locals that no later turn names
      unpack(names["used"], names["all"])
      stale = stale(names["read"])
      S.edits = {}
      before = state
      watched = %i[locals ivars globals consts].flat_map do |space|
        before[space].filter_map { |name, value| [space, name, value] unless name == :_ || call(:is_a, value, ::Module) }
      end
      written = nil
      allocated = GC.stat(:total_allocated_objects)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      Thread.handle_interrupt(RWS::TurnTimeout => :never) do
        begin
          with_soft_clock(soft) do
            S.recording = events
            S.files = {}
            # Which of the session's values the code wrote in place: an element, an ivar, a character.
            result = nil
            raised = nil
            written = WATCH_WRITES.call(watched.map(&:last)) do
              result = call(:eval, BIND, code, file, 1)
            rescue Exception => e # rubocop:disable Lint/RescueException
              raised = e # what it wrote before that is known too
            end
            raise raised if raised

            S.recording = nil
            files = S.files
            S.files = nil
            call(:local_set, BIND, :_, result)
            value = render(result, Integer(frame.fetch("value_chars")))
          end
        rescue RWS::TurnTimeout => e
          status = "timeout"
          error = error_info(e)
        rescue Exception => e # rubocop:disable Lint/RescueException
          status = "error"
          error = error_info(e)
        ensure
          S.recording = nil
          files ||= S.files || {}
          S.files = nil
        end
      end
      ruby_ms = elapsed_ms(started)
      flush_output
      warnings = S.warnings
      S.warnings = nil
      # When a timeout came between, nobody knows what was written: for the snapshot, anything may have been.
      unsaved = (written || watched.map { true }).zip(watched).filter_map { |w, (space, name, _)| "#{space.to_s.chomp('s')}:#{name}" if w }
      S.unsaved |= unsaved
      written = watched.zip(written || []).filter_map { |(space, name, _), w| [space, name] if w }
      now = state
      changes = changes(before, now, events, written)
      note_forms(changes, now)
      note_sources((changes["assigned"] + changes["changed"]).map { _1["name"] }, names["read"], files)
      changes["removed"].each { S.sources.delete(_1) }
      snap_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      snapshot = nil
      losses = []
      Thread.handle_interrupt(RWS::TurnTimeout => :never) do
        with_soft_clock(Integer(frame.fetch("snapshot_ms"))) do
          snapshot, losses = snapshot(Integer(frame.fetch("snapshot_bytes")), S.unsaved, names["all"] || !names["used"].empty? || S.whole)
        end
      rescue RWS::TurnTimeout
        snapshot = nil
        losses = [{ "name" => "(all)", "reason" => "dumping the snapshot passed its time budget" }]
      end
      packs = S.packs.map { |p| [p.id, (p.sent ? nil : [p.bytes].pack("m0"))] }
      S.packs.each { _1.sent = true } if snapshot
      {
        "t" => "result", "turn" => turn, "status" => status, "value" => value, "error" => error,
        "changes" => changes, "warnings" => warnings, "losses" => losses,
        "snapshot" => snapshot && [snapshot].pack("m0"), "packs" => snapshot && packs, "about" => snapshot && notes,
        "stale" => stale, "edited" => S.edits,
        "ms" => { "ruby" => ruby_ms, "snapshot" => elapsed_ms(snap_started) },
        "allocated" => GC.stat(:total_allocated_objects) - allocated,
        "locals" => call(:local_variables, BIND).map(&:to_s), "inventory" => inventory,
      }
    end

    # ---------------------------------------------------------------- restore

    def self.quietly
      out = $stdout
      err = $stderr
      $stdout = StringIO.new
      $stderr = StringIO.new
      yield
    ensure
      $stdout = out
      $stderr = err
    end

    # The project's knowledge files, .rws/*.rb, loaded in name order at the start of every guest, before
    # the session is restored. A file that raises is reported, and the rest still load.
    def self.load_knowledge(frame)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      loaded = []
      errors = []
      S.warnings = []
      Thread.handle_interrupt(RWS::TurnTimeout => :never) do
        with_soft_clock(Integer(frame.fetch("soft_ms"))) do
          Array(frame.fetch("files")).each do |path|
            S.whole ||= File.read(path).include?("TOPLEVEL_BINDING") # its methods may use locals no turn names
            quietly { call(:load, MAIN, String(path)) }
            loaded << path
          rescue RWS::TurnTimeout
            raise
          rescue Exception => e # rubocop:disable Lint/RescueException
            line = (call(:backtrace_locations, e) || []).find { _1.path == path }&.lineno
            errors << { "file" => path, "line" => line, "error" => "#{call(:mod_name, call(:klass, e))}: #{e.message}"[0, 500] }
          end
        end
      rescue RWS::TurnTimeout
        errors << { "file" => nil, "line" => nil, "error" => "loading passed its time budget" }
      end
      S.loaded = value_constants.to_h { ["const:#{_1}", call(:const_get, ::Object, _1, false)] }
                                .merge(globals.transform_keys { "global:#{_1}" })
      IMAGE_MARK.call # the files are loaded again before every restore: they are not in the session's image
      S.warnings = nil
      { "t" => "loaded", "loaded" => loaded, "errors" => errors, "ms" => elapsed_ms(started) }
    end

    # The packs stay as bytes until a turn needs them; their locals are named, so that code that uses them compiles.
    def self.restore_notes(frame)
      return unless frame["about"]

      notes = JSON_PARSE.call(frame["about"])
      bytes = frame["packs"].to_h
      S.next_pack = notes["next"]
      S.whole ||= notes["whole"]
      S.sources = notes["sources"]
      S.recent = notes["recent"] || []
      S.forms = notes["forms"] || {}
      S.packs = notes["packs"].map do |p|
        Pack.new(id: p["id"], names: p["names"], about: p["about"], times: p["times"], bytes: bytes.fetch(p["id"]).unpack1("m0"), sent: true)
      end
      S.packs.each { |p| p.names.each_key { |key| call(:local_set, BIND, key.delete_prefix("local:"), nil) if key.start_with?("local:") } }
    end

    # Loads the session's last image into this box. What could not be made again is reported, and the rest loads.
    def self.restore(frame)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      S.warnings = []
      failed = []
      if (image = frame["snapshot"])
        restore_notes(frame)
        begin
          failed = quietly { IMAGE_LOAD.call(image.unpack1("m0"), BIND) }
          call(:ivars, MAIN).select { _1.start_with?(GLOBAL) }.each do |name|
            access("$#{name.to_s.delete_prefix(GLOBAL)}")[1].call(call(:ivar_remove, MAIN, name))
          end
        rescue RWS::TurnTimeout
          raise
        rescue Exception => e # rubocop:disable Lint/RescueException
          failed = [["(the image)", "#{call(:mod_name, call(:klass, e))}: #{e.message}"]]
        end
      end
      S.warnings = nil
      {
        "t" => "restored", "failed" => failed.map { |what, error| { "what" => what.to_s[0, 300], "error" => error.to_s[0, 500] } },
        "ms" => elapsed_ms(started), "locals" => call(:local_variables, BIND).map(&:to_s), "inventory" => inventory,
      }
    end

    # ---------------------------------------------------------------- the host's calls

    def self.elapsed_ms(started) = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(3)

    # One request from the host: a JSON frame in, a JSON frame out.
    def self.handle(json)
      frame = JSON_PARSE.call(json)
      reply =
        case frame["t"]
        when "run" then run(frame)
        when "restore" then restore(frame)
        when "load" then load_knowledge(frame)
        else { "t" => "unknown", "request" => frame["t"].to_s }
        end
      flush_output
      JSON_GENERATE.call(reply)
    end
  end
end
