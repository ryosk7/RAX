# frozen_string_literal: true
#
# The guest driver (design 6). The host starts it inside the guest's containment as
#   ruby --disable-gems --disable=error_highlight -I<bundled gem libs> driver.rb <project> <scratch>
# It reads frames on fd 3, writes frames on fd 4, and runs each turn of the LLM's Ruby in TOPLEVEL_BINDING
# as turn-NNNN.rb. Everything here runs with the LLM's rights; the host trusts none of it (design 3.2).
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
      write: IO.instance_method(:write),
      load: Kernel.instance_method(:load),
      gets: IO.instance_method(:gets),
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
    MARSHAL_DUMP = Marshal.method(:dump)
    MARSHAL_LOAD = Marshal.method(:load)
    TURN_FILE = /\Aturn-(\d{4,})\.rb\z/
    MAX_FRAME = 64 * 1024 * 1024
    MAIN = TOPLEVEL_BINDING.receiver
    # The driver's mutable state; the module itself is frozen after boot.
    S = Struct.new(:input, :output, :warnings, :recording, :baseline).new
    BIND = TOPLEVEL_BINDING

    def self.call(name, receiver, *args, **kw, &blk) = M.fetch(name).bind_call(receiver, *args, **kw, &blk)

    # ---------------------------------------------------------------- wire

    def self.wire_setup
      S.input = IO.for_fd(3, "rb", autoclose: false)
      S.output = IO.for_fd(4, "wb", autoclose: false)
      S.input.sync = true
      S.output.sync = true
    end

    def self.send_frame(frame)
      line = JSON_GENERATE.call(frame)
      call(:write, S.output, line + "\n") # write, not syswrite: fd 4 may be non-blocking, and write finishes a partial write
    end

    def self.read_frame
      line = call(:gets, S.input, "\n", MAX_FRAME)
      exit!(0) if line.nil? # the host is gone (design 5.1)
      exit!(3) unless line.end_with?("\n")
      JSON_PARSE.call(line)
    end

    # ---------------------------------------------------------------- boot

    def self.boot(project, scratch, knowledge)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      %w[json set date time pp stringio strscan digest pathname did_you_mean].each { require _1 } # Guest::BOOT_LIBS
      const_set(:JSON_GENERATE, JSON.method(:generate))
      const_set(:JSON_PARSE, JSON.method(:parse))
      Regexp.timeout = 10.0
      # Past RLIMIT_FSIZE a write fails with EFBIG instead of killing the guest (design 5.1).
      Signal.trap("XFSZ", "IGNORE")
      ::Object.const_set(:PROJECT, Pathname.new(project).freeze)
      ::Object.const_set(:SCRATCH, Pathname.new(scratch).freeze)
      S.warnings = nil
      S.recording = nil
      install_warning_capture
      install_definition_hooks
      S.baseline = call(:constants, ::Object).to_h { [_1, true] }
      wire_setup
      # The LLM's code cannot redefine the driver: a patch would also be a definition statement, run again on
      # every restore, and would break every later guest of the session (design 8.4, 11 T8).
      [self, singleton_class, Limited, Limited::Full].each(&:freeze)
      send_frame("t" => "boot", "ruby" => RUBY_VERSION, "platform" => RUBY_PLATFORM,
                 "containment" => containment_report(project, scratch, knowledge),
                 "boot_ms" => elapsed_ms(started), "locals" => [])
    end

    # What the guest can see of its own containment (design 5.4). The host decides whether it is enough.
    def self.containment_report(project, scratch, knowledge)
      report = {}
      if File.readable?("/proc/self/status")
        status = File.read("/proc/self/status")
        %w[Seccomp NoNewPrivs CapEff CapBnd].each { report[_1] = status[/^#{_1}:\s*(\S+)/, 1] }
        report["cgroup"] = File.read("/proc/self/cgroup").strip
      end
      # Writes that must fail: the project, and a path outside the project and scratch.
      report["write_project"] = probe_write(File.join(project, ".rax-containment-probe"))
      report["write_outside"] = probe_write(File.join(File.dirname(scratch), ".rax-containment-probe"))
      report["write_scratch"] = probe_write(File.join(scratch, ".rax-containment-probe"))
      report["write_knowledge"] = probe_write(File.join(knowledge, ".rax-containment-probe")) if knowledge
      report
    end

    def self.probe_write(path)
      File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |f| f.write("x") }
      File.delete(path)
      "allowed"
    rescue SystemCallError => e
      e.class.name.split("::").last
    end

    def self.install_warning_capture
      driver = self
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
      call(:constants, ::Object).filter_map do |name|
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
      modules = call(:constants, ::Object).filter_map do |name|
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
        consts: call(:constants, ::Object).to_h { [_1, call(:const_get, ::Object, _1, false)] },
        methods: object_methods.to_h { [_1, true] },
      }
    end

    def self.changes(before, after, events)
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
      { "defined" => defined.uniq, "assigned" => assigned, "removed" => removed }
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

    # Dumps every name on its own; what Marshal refuses, or what passes the cap, is a loss (design 8.3).
    def self.snapshot(cap)
      dumped = {}
      losses = []
      total = 0
      named_values.each do |key, value|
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
      allocated = GC.stat(:total_allocated_objects)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      Thread.handle_interrupt(Rax::TurnTimeout => :never) do
        begin
          with_soft_clock(soft) do
            S.recording = events
            result = call(:eval, BIND, code, file, 1)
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
      changes = changes(before, state, events)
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
        "locals" => call(:local_variables, BIND).map(&:to_s), "inventory" => inventory,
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
      quietly { call(:eval, BIND, String(defn.fetch("code")), file, Integer(defn.fetch("line"))) }
      nil
    rescue Exception => e # rubocop:disable Lint/RescueException
      "#{file}:#{defn['line']}: #{call(:mod_name, call(:klass, e))}: #{e.message}"[0, 500]
    end

    def self.load_snapshot(bytes)
      dropped = []
      return dropped if bytes.nil?

      table = MARSHAL_LOAD.call(bytes.unpack1("m0"))
      table.each do |key, dump|
        kind, name = key.split(":", 2)
        begin
          value = MARSHAL_LOAD.call(dump)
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

    def self.restore(frame)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      S.warnings = []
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

    # ---------------------------------------------------------------- main loop

    def self.elapsed_ms(started) = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(3)

    def self.main(project, scratch, knowledge)
      boot(project, scratch, knowledge)
      loop do
        frame = read_frame
        reply =
          case frame["t"]
          when "run" then run(frame)
          when "restore" then restore(frame)
          when "load" then load_knowledge(frame)
          else exit!(4)
          end
        flush_output
        send_frame(reply)
      end
    end
  end
end

# The ISeq cache (design 6.1): files the host compiled, found by path, size and mtime; anything else compiles.
if (Rax::Driver::ISEQ = ARGV[2]) != "-"
  class << RubyVM::InstructionSequence
    def load_iseq(path)
      st = File.stat(path)
      file = File.join(Rax::Driver::ISEQ, "#{path.tr('/', '%')}-#{st.size}-#{st.mtime.to_i}.bin")
      File.exist?(file) ? load_from_binary(File.binread(file)) : nil
    rescue StandardError
      nil
    end
  end
end

# No top-level locals here: they would leak into the binding the LLM's code runs in.
Rax::Driver.main(*ARGV.shift(4).then { |a| [a[0], a[1], a[3] == "-" ? nil : a[3]] })
