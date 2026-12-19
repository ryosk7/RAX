# frozen_string_literal: true
#
# The guest driver (design 6; rax-next 4). The host evaluates this file in the project's restricted Ruby::Box and
# calls Rax::Driver.boot and Rax::Driver.handle with JSON strings; each returns a JSON string. It runs each turn of
# the LLM's Ruby in the box's TOPLEVEL_BINDING as turn-NNNN.rb. Everything here runs with the box's rights, not
# the host's: the host trusts none of it (design 3.2), and passes it no object but strings.
#
# The driver defines no top-level locals: they would be the LLM's (design 4).

module Rax
  # Raised in the main thread when a turn passes its soft wall clock (design 7.3). An Exception, not a
  # StandardError, so that a plain `rescue` in the LLM's code does not swallow it.
  class TurnTimeout < Exception; end # rubocop:disable Lint/InheritException

  module Driver
    # Methods captured at boot and called with bind_call, so that the LLM's monkey patches do not change the
    # driver's own I/O, dumping and reflection (design 6.1).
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
      mod_name: Module.instance_method(:name),
      constants: Module.instance_method(:constants),
      const_get: Module.instance_method(:const_get),
      const_defined: Module.instance_method(:const_defined?),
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
    MARSHAL_DUMP = Marshal.method(:dump)
    MARSHAL_LOAD = Marshal.method(:load)
    TURN_FILE = /\Aturn-(\d{4,})\.rb\z/
    MAIN = TOPLEVEL_BINDING.receiver
    # The driver's mutable state; the module itself is frozen after boot.
    S = Struct.new(:warnings, :recording, :baseline, :kept, :sources).new
    MAX_KEPT = 30
    MAX_KEPT_CHARS = 300
    BIND = TOPLEVEL_BINDING

    def self.call(name, receiver, *args, **kw, &blk) = M.fetch(name).bind_call(receiver, *args, **kw, &blk)

    # ---------------------------------------------------------------- boot

    def self.boot(project)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      %w[json set date time pp stringio strscan digest pathname did_you_mean].each { require _1 } # Guest::BOOT_LIBS
      const_set(:JSON_GENERATE, JSON.method(:generate))
      const_set(:JSON_PARSE, JSON.method(:parse))
      ::Object.const_set(:PROJECT, Pathname.new(project).freeze)
      S.warnings = nil
      S.recording = nil
      S.kept = []
      S.sources = {}
      install_keep
      install_warning_capture
      install_definition_hooks
      S.baseline = call(:constants, ::Object, false).to_h { [_1, true] }
      # The LLM's code cannot redefine the driver: a patch would also be a definition statement, run again on
      # every restore, and would break every later guest of the session (design 8.4, 11 T8).
      [self, singleton_class, Limited, Limited::Full].each(&:freeze)
      JSON_GENERATE.call("t" => "boot", "ruby" => RUBY_VERSION, "platform" => RUBY_PLATFORM,
                         "boot_ms" => elapsed_ms(started), "locals" => [])
    end

    # keep "note": a note the session keeps for the next Claude Code or Codex session and across a compaction of the
    # context (the SessionStart hook prints them); keep with no note lists them; keep "note", drop: true removes one.
    def self.install_keep
      kept = S
      # A private method of Object, as a top-level def would be, so the session's own `def keep` replaces it.
      ::Object.send(:define_method, :keep) do |note = nil, drop: false|
        if note
          text = note.to_s[0, MAX_KEPT_CHARS]
          drop ? kept.kept.delete(text) : (kept.kept << text unless kept.kept.include?(text))
          kept.kept.shift while kept.kept.size > MAX_KEPT
        end
        kept.kept.dup
      end
      ::Object.send(:private, :keep)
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

    # method_added, singleton_method_added and const_added, prepended to Module, see every definition made
    # with def, define_method or eval; the before/after diffs catch what an LLM-defined hook hides (design 7.2).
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

    # [key, value] for every name a snapshot keeps: locals, main's ivars, top-level value constants.
    def self.named_values
      call(:local_variables, BIND).reject { _1 == :_ }.map { ["local:#{_1}", call(:local_get, BIND, _1)] } +
        call(:ivars, MAIN).map { ["ivar:#{_1}", call(:ivar_get, MAIN, _1)] } +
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

    # Everything the session holds, for the index and the SessionStart summary (design 10.3).
    def self.inventory
      values = named_values.map do |key, value|
        { "name" => key.split(":", 2)[1] }.merge(describe(value))
      end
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
      { "values" => values, "methods" => methods, "modules" => modules }
    end

    # ---------------------------------------------------------------- a turn

    def self.state
      {
        locals: call(:local_variables, BIND).to_h { [_1, call(:local_get, BIND, _1)] },
        ivars: call(:ivars, MAIN).to_h { [_1, call(:ivar_get, MAIN, _1)] },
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
      removed = []
      %i[locals ivars consts].each do |space|
        b = before[space]
        a = after[space]
        a.each do |name, value|
          next if name == :_
          next if space == :consts && (call(:is_a, value, ::Module) || S.baseline.key?(name))
          next if b.key?(name) && call(:equal, b[name], value)

          assigned << { "name" => name.to_s }.merge(describe(value))
        end
        (b.keys - a.keys).each { removed << _1.to_s }
      end
      changed = written.filter_map do |space, name|
        value = after[space][name]
        { "name" => name.to_s }.merge(describe(value)) if after[space].key?(name) && call(:equal, before[space][name], value)
      end
      { "defined" => defined.uniq, "assigned" => assigned, "changed" => changed, "removed" => removed }
    end

    # Renders the value with PP.singleline_pp into a buffer that stops at the limit, so a huge value is never
    # fully rendered (design 7.4).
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
    rescue Rax::TurnTimeout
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

    # Runs a block with Rax::TurnTimeout raised in this thread after ms. The interrupt is only delivered inside
    # the block; one that arrives after the block has ended is consumed, never left for the next turn.
    def self.with_soft_clock(ms)
      main = Thread.current
      timer = Thread.new do
        sleep(ms / 1000.0)
        main.raise(Rax::TurnTimeout, "the turn passed its soft time budget of #{ms} ms")
      end
      Thread.handle_interrupt(Rax::TurnTimeout => :immediate) { yield }
    ensure
      timer&.kill
      timer&.join
      begin
        Thread.handle_interrupt(Rax::TurnTimeout => :immediate) { nil } if Thread.pending_interrupt?
      rescue Rax::TurnTimeout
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

    # The source the driver evaluated, by file, so a proc made there can be found again by its node id.
    def self.remember_source(file, line, code)
      (S.sources[file] ||= []) << [line, code]
      S.sources[file].shift while S.sources[file].size > 64
    end

    PROC_CLASS = ::Proc
    PROCS_KEY = "\0procs"

    # A proc that closes over the session's top level, and nothing else, kept as its source: restoring evaluates the
    # source in the same top-level binding, so it sees the session's locals as before. [file, line, text]
    def self.proc_source(pr)
      binding = pr.binding
      raise TypeError, "a proc made inside a method or block is not kept" unless
        call(:equal, binding.receiver, MAIN) && binding.local_variables.all? { call(:local_variables, BIND).include?(_1) } &&
        binding.eval("__method__").nil?

      iseq = RubyVM::InstructionSequence.of(pr) or raise TypeError, "a proc without Ruby source is not kept"
      id = iseq.to_a[4][:node_id]
      line = iseq.first_lineno
      require "prism"
      Array(S.sources[iseq.path]).reverse_each do |start, code|
        node = Prism.parse(code, line: start).value.breadth_first_search { _1.node_id == id }
        next unless node && node.location.start_line == line

        text = node.is_a?(Prism::LambdaNode) ? node.slice : "#{pr.lambda? ? 'lambda' : 'proc'} #{node.slice}"
        return [iseq.path, line, text]
      end
      raise TypeError, "the source of the proc is no longer known"
    end

    # A Proc, or a Hash with a default proc: [kind, proc source, Marshal of the hash without it].
    def self.proc_entry(value)
      if call(:is_a, value, PROC_CLASS)
        ["proc", proc_source(value), nil]
      elsif call(:is_a, value, ::Hash) && value.default_proc
        plain = value.dup
        plain.default_proc = nil
        ["hash", proc_source(value.default_proc), MARSHAL_DUMP.call(plain)]
      end
    end

    # Dumps every name on its own; what Marshal refuses, or what passes the cap, is a loss (design 8.3). Procs over
    # the top level and default procs are kept as source.
    def self.snapshot(cap)
      dumped = {}
      procs = {}
      losses = []
      total = 0
      named_values.each do |key, value|
        if (entry = proc_entry(value))
          procs[key] = entry
          next
        end
        bytes = MARSHAL_DUMP.call(value)
        if total + bytes.bytesize > cap
          losses << { "name" => key.split(":", 2)[1], "reason" => "the snapshot passed its size limit" }
          next
        end
        total += bytes.bytesize
        dumped[key] = bytes
      rescue Rax::TurnTimeout
        raise
      rescue Exception => e # rubocop:disable Lint/RescueException
        losses << { "name" => key.split(":", 2)[1], "reason" => "#{call(:mod_name, call(:klass, e))}: #{e.message}"[0, 300] }
      end
      dumped[PROCS_KEY] = procs unless procs.empty?
      [MARSHAL_DUMP.call(dumped), losses]
    end

    def self.run(frame)
      turn = Integer(frame.fetch("turn"))
      code = String(frame.fetch("code"))
      soft = Integer(frame.fetch("soft_ms"))
      file = format("turn-%04d.rb", turn)
      status = "ok"
      value = nil
      error = nil
      events = []
      S.warnings = []
      before = state
      watched = %i[locals ivars consts].flat_map do |space|
        before[space].filter_map { |name, value| [space, name, value] unless name == :_ || call(:is_a, value, ::Module) }
      end
      written = []
      remember_source(file, 1, code)
      allocated = GC.stat(:total_allocated_objects)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      Thread.handle_interrupt(Rax::TurnTimeout => :never) do
        begin
          with_soft_clock(soft) do
            S.recording = events
            # Which of the session's values the code wrote in place: an element, an ivar, a character.
            result = nil
            written = WATCH_WRITES.call(watched.map(&:last)) { result = call(:eval, BIND, code, file, 1) }
            S.recording = nil
            call(:local_set, BIND, :_, result)
            value = render(result, Integer(frame.fetch("value_chars")))
          end
        rescue Rax::TurnTimeout => e
          status = "timeout"
          error = error_info(e)
        rescue Exception => e # rubocop:disable Lint/RescueException
          status = "error"
          error = error_info(e)
        ensure
          S.recording = nil
        end
      end
      ruby_ms = elapsed_ms(started)
      flush_output
      warnings = S.warnings
      S.warnings = nil
      changes = changes(before, state, events, watched.zip(written).filter_map { |(space, name, _), w| [space, name] if w })
      snap_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      snapshot = nil
      losses = []
      Thread.handle_interrupt(Rax::TurnTimeout => :never) do
        with_soft_clock(Integer(frame.fetch("snapshot_ms"))) do
          snapshot, losses = snapshot(Integer(frame.fetch("snapshot_bytes")))
        end
      rescue Rax::TurnTimeout
        snapshot = nil
        losses = [{ "name" => "(all)", "reason" => "dumping the snapshot passed its time budget" }]
      end
      {
        "t" => "result", "turn" => turn, "status" => status, "value" => value, "error" => error,
        "changes" => changes, "warnings" => warnings, "losses" => losses,
        "snapshot" => snapshot && [snapshot].pack("m0"),
        "ms" => { "ruby" => ruby_ms, "snapshot" => elapsed_ms(snap_started) },
        "allocated" => GC.stat(:total_allocated_objects) - allocated,
        "locals" => call(:local_variables, BIND).map(&:to_s), "inventory" => inventory, "kept" => S.kept.dup,
      }
    end

    # ---------------------------------------------------------------- restore (design 8.5)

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

    # The project's knowledge files, .rax/*.rb (D-0021), loaded in name order at the start of every guest, before
    # the session is restored. A file that raises is reported, and the rest still load.
    def self.load_knowledge(frame)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      loaded = []
      errors = []
      S.warnings = []
      Thread.handle_interrupt(Rax::TurnTimeout => :never) do
        with_soft_clock(Integer(frame.fetch("soft_ms"))) do
          Array(frame.fetch("files")).each do |path|
            quietly { call(:load, MAIN, String(path)) }
            loaded << path
          rescue Rax::TurnTimeout
            raise
          rescue Exception => e # rubocop:disable Lint/RescueException
            line = (call(:backtrace_locations, e) || []).find { _1.path == path }&.lineno
            errors << { "file" => path, "line" => line, "error" => "#{call(:mod_name, call(:klass, e))}: #{e.message}"[0, 500] }
          end
        end
      rescue Rax::TurnTimeout
        errors << { "file" => nil, "line" => nil, "error" => "loading passed its time budget" }
      end
      S.warnings = nil
      { "t" => "loaded", "loaded" => loaded, "errors" => errors, "ms" => elapsed_ms(started) }
    end

    def self.run_definition(defn)
      file = format("turn-%04d.rb", Integer(defn.fetch("turn")))
      remember_source(file, Integer(defn.fetch("line")), String(defn.fetch("code")))
      quietly { call(:eval, BIND, String(defn.fetch("code")), file, Integer(defn.fetch("line"))) }
      nil
    rescue Exception => e # rubocop:disable Lint/RescueException
      "#{file}:#{defn['line']}: #{call(:mod_name, call(:klass, e))}: #{e.message}"[0, 500]
    end

    def self.load_snapshot(bytes)
      dropped = []
      return dropped if bytes.nil?

      table = MARSHAL_LOAD.call(bytes.unpack1("m0"))
      procs = table.delete(PROCS_KEY) || {}
      table.merge(procs).each do |key, dump|
        kind, name = key.split(":", 2)
        begin
          value = procs.key?(key) ? restore_proc(*dump) : MARSHAL_LOAD.call(dump)
          case kind
          when "local" then call(:local_set, BIND, name.to_sym, value)
          when "ivar" then call(:ivar_set, MAIN, name.to_sym, value)
          when "const"
            ::Object.send(:remove_const, name.to_sym) if call(:const_defined, ::Object, name, false)
            ::Object.const_set(name, value)
          end
        rescue Exception => e # rubocop:disable Lint/RescueException
          dropped << { "name" => name, "reason" => "#{call(:mod_name, call(:klass, e))}: #{e.message}"[0, 300] }
        end
      end
      dropped
    end

    def self.restore_proc(kind, (file, line, text), hash_bytes)
      remember_source(file, line, text)
      pr = quietly { call(:eval, BIND, text, file, line) }
      return pr if kind == "proc"

      hash = MARSHAL_LOAD.call(hash_bytes)
      hash.default_proc = pr
      hash
    end

    def self.restore(frame)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      S.warnings = []
      S.kept.replace(Array(frame["kept"]).grep(String).first(MAX_KEPT).map { _1[0, MAX_KEPT_CHARS] })
      definitions = Array(frame.fetch("definitions"))
      failed = definitions.filter_map { |d| (err = run_definition(d)) && [d, err] }
      dropped = load_snapshot(frame["snapshot"])
      failed = failed.filter_map { |d, _| (err = run_definition(d)) && [d, err] }
      S.warnings = nil
      {
        "t" => "restored",
        "failed_definitions" => failed.map { |d, err| { "turn" => d["turn"], "line" => d["line"], "error" => err } },
        "dropped" => dropped, "ms" => elapsed_ms(started), "locals" => call(:local_variables, BIND).map(&:to_s), "inventory" => inventory,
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
