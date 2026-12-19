# frozen_string_literal: true

require "json"
require "tmpdir"
require "fileutils"
require "rax/analysis"
require "rax/guest"
require "rax/edits"
require "rax/journal"
require "rax/limits"
require "rax/observation"
require "rax/ruby_install"
require "rax/store"

module Rax
  VERSION = "0.1.0"

  # A project's Ruby session (design 3.3, 8): the guest, its record in the store, and the turns. The session
  # that holds the project's lock owns it and journals every turn; any other is ephemeral and writes nothing
  # to the store (design 8.6). The guest's writes to the project are journaled by the box, one directory of
  # edits/ per box, and a turn's writes can be undone (rax-next 3).
  class Session
    # What one call of the ruby tool returns: the observation and whether it is an error for the client.
    Reply = Data.define(:text, :error)

    EPHEMERAL_NOTE = "ephemeral session: another Claude Code session owns this project's Ruby session; " \
                     "nothing from this one is kept"

    attr_reader :store, :limits, :turns

    def initialize(project:, home: Store.home, limits: nil, clock: -> { Time.now })
      @store = Store.new(home, project)
      @limits = limits || Limits.load(File.join(home, "config.json"))
      @clock = clock
      @ruby = RubyInstall.current
      @mutex = Mutex.new
      @notes = []
      @guest = nil
      @ephemeral = !@store.lock!
      if @ephemeral
        @edits_root = File.realpath(Dir.mktmpdir("rax-ephemeral-"))
        records = @store.exist? ? Journal.read(@store.dir) : []
        @journal = nil
      else
        @store.create!
        @edits_root = @store.edits
        @journal = Journal.open(@store.dir, clock: @clock)
        records = @journal.records
      end
      load_state(records)
      if @journal && records.none? { _1["t"] == "session_open" }
        @journal.append_durable(:session_open, project: project, ruby: @ruby.version, platform: RUBY_PLATFORM,
                                               rax_version: VERSION)
      end
    end

    def ephemeral? = @ephemeral

    # Starts and restores the guest now, so that the first call seldom waits (design 8.5). Errors are kept
    # for the first call to report.
    def warm_up
      @mutex.synchronize { ensure_guest("new") }
    rescue ContainmentUnavailable, Guest::Killed => e
      @warm_error = e
      nil
    end

    # One call of the ruby tool (design 3.3).
    def run(code, timeout_s: nil)
      @mutex.synchronize { run_locked(code.to_s, timeout_s) }
    end

    # Kills the guest, archives the project's directory, and starts empty (design 8.7).
    def reset
      @mutex.synchronize do
        stop_guest
        return Reply.new(text: "#{EPHEMERAL_NOTE}; reset only works in the owning session", error: true) if @ephemeral

        @journal.close
        @store.unlock
        @edits_dir = nil
        archive = @store.archive!
        @store.lock!
        @store.create!
        @journal = Journal.open(@store.dir, clock: @clock)
        @journal.append_durable(:session_open, project: @store.project, ruby: @ruby.version, platform: RUBY_PLATFORM,
                                               rax_version: VERSION)
        @journal.append_durable(:session_reset, archive: archive)
        load_state([])
        Reply.new(text: "the session was reset; the old one is in #{archive}", error: false)
      end
    end

    def close
      @mutex.synchronize do
        stop_guest
        @journal&.close
        @store.unlock
        FileUtils.rm_rf(@edits_root) if @ephemeral
      end
    end

    def guest_alive? = !!@guest&.alive?

    # Puts back the files the latest turn with writes changed, as they were before it (rax-next 3). Each call
    # goes one such turn further back.
    def undo
      @mutex.synchronize do
        return Reply.new(text: "#{EPHEMERAL_NOTE}; undo only works in the owning session", error: true) if @ephemeral

        edit = @edit_turns.last
        return Reply.new(text: "no turn has writes left to undo", error: false) unless edit

        dir = File.join(@store.dir, edit["dir"])
        entries, = Edits.read(dir, edit["from"])
        entries = entries.first(edit["to"] - edit["from"])
        restored, problems = Edits.undo(@store.project, dir, entries)
        @edit_turns.pop
        journal(:turn_undone, turn: edit["turn"], restored: restored, problems: problems)
        lines = ["turn #{edit['turn']} undone: #{restored.empty? ? 'nothing to restore' : restored.join(', ')}"]
        problems.each { lines << "not restored: #{_1}" }
        Reply.new(text: lines.join("\n"), error: !problems.empty?)
      end
    end

    private

    # ---------------------------------------------------------------- state from the journal

    # The turns so far, the definition statements to restore, the latest snapshot and the session's locals.
    def load_state(records)
      @turns = 0
      @codes = {}
      @definitions = []
      @locals = []
      @losses = []
      @snapshot_turn = nil
      @snapshot_bytes = nil
      @inventory = nil
      @edit_turns = []
      @kept = []
      blobs = @journal ? @journal.blobs : (@store.exist? ? BlobStore.new(@store.path("blobs")) : nil)
      records.each do |r|
        case r["t"]
        when "turn_begin"
          @turns = [@turns, r["turn"].to_i].max
        when "turn_end"
          turn = r["turn"].to_i
          code = blobs.get(r["code_ref"]).force_encoding(Encoding::UTF_8)
          @codes[turn] = code
          Array(r["definitions"]).each do |d|
            @definitions << { "turn" => turn, "line" => d["line"], "code" => code.byteslice(d["from"], d["to"] - d["from"]) }
          end
          @locals = Array(r["locals"])
          @losses = Array(r["losses"])
          @kept = Array(r["kept"]).grep(String) if r.key?("kept")
          @snapshot_turn = r["snapshot"] if r["snapshot"]
        when "turn_killed"
          @turns = [@turns, r["turn"].to_i].max
        when "turn_edits"
          @edit_turns << r.slice("turn", "dir", "from", "to")
        when "turn_undone"
          @edit_turns.reject! { _1["turn"] == r["turn"] }
        end
      end
      @snapshot_bytes = @store.read_snapshot(@snapshot_turn) if @snapshot_turn
      @restore_pending = @turns.positive?
    end

    # ---------------------------------------------------------------- the guest

    def spec
      Guest::Spec.new(ruby: @ruby, project: @store.project, limits: @limits, journal: new_edits_dir,
                      knowledge: knowledge_dir)
    end

    # A directory of edits/ for one box: a box numbers its entries from 0.
    def new_edits_dir
      FileUtils.mkdir_p(@edits_root, mode: 0o700)
      n = Dir.children(@edits_root).filter_map { _1[/\A\d+\z/]&.to_i }.max.to_i + 1
      dir = File.join(@edits_root, format("%06d", n))
      Dir.mkdir(dir, 0o700)
      @edits_dir = dir
      @edits_lines = 0
      dir
    end

    # The project's knowledge directory, .rax (D-0021): created when missing; anything but a real directory (a link
    # above all) stops the session, since the guest may write there.
    def knowledge_dir
      dir = File.join(@store.project, ".rax")
      begin
        Dir.mkdir(dir, 0o755) unless File.exist?(dir) || File.symlink?(dir)
      rescue Errno::EEXIST
        nil
      end
      st = File.lstat(dir)
      raise ContainmentUnavailable, "#{dir} is not a directory (a link or a file); the guest may write there" unless st.directory?

      dir
    end

    def ensure_guest(reason)
      return @guest if @guest&.alive?

      if @warm_error
        error = @warm_error
        @warm_error = nil
        raise error
      end
      @guest = start_guest
      load_knowledge
      restore(reason)
      @guest
    end

    def start_guest = Guest.start(spec)

    # Loads .rax/*.rb into a new guest, in name order, and notes what loaded and what failed. A load the guest does
    # not survive (a hang, a crash) is noted, and the session goes on in a new guest without them.
    def load_knowledge
      dir = knowledge_dir
      files = Dir.glob("*.rb", base: dir).sort.map { File.join(dir, _1) }.select { File.lstat(_1).file? }
      return if files.empty?

      reply = @guest.request({ "t" => "load", "files" => files, "soft_ms" => @limits.soft_ms },
                             timeout_ms: @limits.hard_ms)
      raise Guest::Killed.new("broken_frame", "expected loaded") unless reply["t"] == "loaded"

      @guest.take_output
      loaded = Array(reply["loaded"]).map { File.basename(_1.to_s) }
      errors = Array(reply["errors"]).map do |e|
        where = e["file"] ? ".rax/#{File.basename(e['file'].to_s)}#{e['line'] ? ":#{e['line']}" : ''}" : ".rax"
        "#{where}: #{e['error']}"
      end
      journal(:knowledge_load, loaded: loaded, errors: errors)
      @notes << "loaded .rax: #{loaded.join(', ')}" unless loaded.empty?
      errors.each { @notes << "not loaded: #{_1}" }
    rescue Guest::Killed => e
      @notes << ".rax was not loaded: the guest was stopped while loading it (#{e.message})"
      journal(:knowledge_load, loaded: [], errors: ["killed: #{e.message}"])
      @guest = start_guest
    end

    def stop_guest
      @guest&.kill
      @guest = nil
    end

    def restore(reason)
      boot_ms = @guest.boot["boot_ms"]
      if @definitions.empty? && @snapshot_bytes.nil? && @kept.empty?
        journal(:guest_start, reason: reason, boot_ms: boot_ms, restore_ms: 0, failed_definitions: [], dropped: [])
        return
      end

      frame = { "t" => "restore", "definitions" => @definitions, "kept" => @kept,
                "snapshot" => @snapshot_bytes && [@snapshot_bytes].pack("m0") }
      reply = @guest.request(frame, timeout_ms: @limits.boot_ms)
      raise Guest::Killed.new("broken_frame", "expected restored") unless reply["t"] == "restored"

      @guest.take_output
      failed = Array(reply["failed_definitions"]).select { _1.is_a?(Hash) }
      dropped = Array(reply["dropped"]).select { _1.is_a?(Hash) }
      @locals = Array(reply["locals"]).grep(String)
      journal(:guest_start, reason: reason, boot_ms: boot_ms, restore_ms: reply["ms"], failed_definitions: failed,
                            dropped: dropped)
      values = Array(reply.dig("inventory", "values")).size
      @notes << Observation.restored(turns: @turns, definitions: @definitions.size, values: values,
                                     ms: reply["ms"], failed: failed, dropped: dropped, losses: @losses)
    end

    def journal(type, **fields)
      @journal&.append_durable(type, **fields)
    end

    def blob(bytes)
      @journal ? @journal.blobs.put(bytes.b) : nil
    end

    # ---------------------------------------------------------------- a turn

    def take_notes
      notes = @notes
      notes = [EPHEMERAL_NOTE, *notes] if @ephemeral
      @notes = []
      notes
    end

    def run_locked(code, timeout_s)
      turn = @turns + 1
      file = format("turn-%04d.rb", turn)
      if (error = Analysis.syntax_error(code, @locals, file))
        return Reply.new(text: Observation.syntax_error(turn: turn, text: error, notes: take_notes), error: true)
      end

      begin
        ensure_guest(@restore_pending ? "restore" : "new")
      rescue ContainmentUnavailable => e
        return Reply.new(text: "the ruby tool cannot run: #{e.message}", error: true)
      rescue Guest::Killed => e
        stop_guest
        return Reply.new(text: "the Ruby guest could not start or restore the session (#{e.message}); if this " \
                               "keeps happening, ruby_reset starts a new session and archives this one", error: true)
      end
      @restore_pending = false
      background = @guest.take_output
      background = nil if background.stdout.empty? && background.stderr.empty?
      soft = soft_ms(timeout_s)
      @turns = turn
      @codes[turn] = code
      journal(:turn_begin, turn: turn, code_ref: blob(code))
      frame = { "t" => "run", "turn" => turn, "code" => code, "soft_ms" => soft, "value_chars" => @limits.value_chars,
                "snapshot_ms" => [@limits.hard_extra_ms / 2, 1000].max, "snapshot_bytes" => @limits.snapshot_bytes }
      reply = begin
        @guest.request(frame, timeout_ms: soft + @limits.hard_extra_ms)
      rescue Guest::Killed => e
        return killed(turn, e.limit)
      end
      unless reply["t"] == "result" && reply["turn"] == turn && %w[ok error timeout].include?(reply["status"])
        @guest.kill
        return killed(turn, "broken_frame")
      end
      finish(turn, code, reply, background)
    end

    def soft_ms(timeout_s)
      return @limits.soft_ms unless timeout_s.is_a?(Integer) && timeout_s.positive?

      [timeout_s * 1000, @limits.soft_ms].min
    end

    # The project paths this turn wrote, journaled as turn_edits, and a line for each that changed.
    def take_edits(turn)
      return [] unless @edits_dir

      entries, lines = Edits.read(@edits_dir, @edits_lines)
      from = @edits_lines
      @edits_lines = lines
      return [] if entries.empty?

      unless @ephemeral
        record = { "turn" => turn, "dir" => @edits_dir.delete_prefix(@store.dir + "/"), "from" => from, "to" => lines }
        @edit_turns << record
        journal(:turn_edits, **record.transform_keys(&:to_sym))
      end
      Edits.summary(@store.project, @edits_dir, entries)
    end

    def edit_notes(turn)
      changed = take_edits(turn)
      changed.empty? ? [] : ["files written: #{changed.join(', ')}"]
    end

    def finish(turn, code, reply, background)
      output = @guest.take_output
      @notes.concat(edit_notes(turn))
      error = reply["error"].is_a?(Hash) ? reply["error"] : nil
      caret = error && caret_for(error)
      defined_lines = Array(reply.dig("changes", "defined")).filter_map do |d|
        d.is_a?(Hash) && d["at"].is_a?(String) && d["at"].start_with?(format("turn-%04d.rb:", turn)) && d["at"].split(":").last.to_i
      end
      error_line = error && this_turn_line(error, turn)
      statements = Analysis.definitions(code, @locals, defined_lines: defined_lines, error_line: error_line)
      definitions = statements.map { { "line" => _1.line, "last_line" => _1.last_line, "from" => _1.from, "to" => _1.to } }
      definitions.each do |d|
        @definitions << { "turn" => turn, "line" => d["line"], "code" => code.byteslice(d["from"], d["to"] - d["from"]) }
      end
      snapshot = reply["snapshot"].is_a?(String) ? reply["snapshot"].unpack1("m0") : nil
      @locals = Array(reply["locals"]).grep(String)
      @kept = Array(reply["kept"]).grep(String).first(30).map { _1.scrub[0, 300] }
      previous_losses = @losses.map { _1["name"] }
      @losses = Array(reply["losses"]).select { _1.is_a?(Hash) }
      new_losses = @losses.reject { previous_losses.include?(_1["name"]) }
      if snapshot
        @snapshot_bytes = snapshot
        @snapshot_turn = turn
        @store.write_snapshot(turn, snapshot) unless @ephemeral
      end
      unless @ephemeral
        @journal.append_durable(
          :turn_end, turn: turn, status: reply["status"],
                     value_ref: blob(JSON.generate(reply["value"])), output_ref: blob(output_blob(output)),
                     error_ref: error && blob(JSON.generate(error)), changes_ref: blob(JSON.generate(reply["changes"])),
                     code_ref: blob(code), definitions: definitions, snapshot: snapshot ? turn : nil,
                     locals: @locals, losses: @losses, kept: @kept, ms: json_ms(reply["ms"]), allocated: reply["allocated"].is_a?(Integer) ? reply["allocated"] : 0,
        )
        write_index(reply["inventory"])
      end
      text = Observation.turn(reply: reply.merge("losses" => new_losses), output: output, caret: caret, limits: @limits, notes: take_notes,
                              background: background)
      Reply.new(text: text, error: reply["status"] != "ok")
    end

    def json_ms(ms)
      return {} unless ms.is_a?(Hash)

      ms.slice("ruby", "snapshot").select { |_, v| v.is_a?(Numeric) }.transform_values(&:to_f)
    end

    def output_blob(output) = JSON.generate("stdout" => output.stdout.dup.force_encoding("UTF-8").scrub,
                                            "stderr" => output.stderr.dup.force_encoding("UTF-8").scrub,
                                            "dropped" => output.dropped)

    # The innermost frame in this turn's file.
    def this_turn_line(error, turn)
      prefix = format("turn-%04d.rb:", turn)
      frame = Array(error["frames"]).grep(String).find { _1.start_with?(prefix) }
      frame && frame.delete_prefix(prefix).to_i
    end

    def caret_for(error)
      turn = error["turn"]
      return nil unless turn.is_a?(Integer) && @codes[turn]

      Analysis.caret(@codes[turn], @locals, error["node_id"], error["class"])
    end

    def write_index(inventory)
      inventory = {} unless inventory.is_a?(Hash)
      @store.write_index(
        "turns" => @turns, "updated_at" => @clock.call.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "values" => clean_list(inventory["values"], %w[name class size]),
        "methods" => clean_list(inventory["methods"], %w[name arity at]),
        "modules" => clean_list(inventory["modules"], %w[name kind at]),
        "losses" => clean_list(@losses, %w[name reason]),
        "kept" => @kept,
      )
    end

    # Guest data reduced to the named string and integer fields, for CanonicalJSON.
    def clean_list(list, keys)
      Array(list).first(500).filter_map do |item|
        next unless item.is_a?(Hash)

        item.slice(*keys).select { |_, v| v.is_a?(String) || v.is_a?(Integer) || v.nil? }
            .transform_values { _1.is_a?(String) ? _1.scrub[0, 300] : _1 }
      end
    end

    def killed(turn, limit)
      output = @guest ? @guest.take_output : Guest::Output.new(stdout: "", stderr: "", dropped: 0)
      stop_guest
      @notes.concat(edit_notes(turn))
      journal(:turn_killed, turn: turn, limit: limit, output_ref: blob(output_blob(output)))
      notes = take_notes
      begin
        ensure_guest("kill")
      rescue ContainmentUnavailable, Guest::Killed => e
        stop_guest
        notes << "the guest could not be restarted: #{e.message}"
      end
      text = Observation.killed(turn: turn, limit: limit, output: output, limits: @limits,
                                previous: turn - 1, notes: notes)
      text += "\n#{take_notes.join("\n")}" unless @notes.empty?
      Reply.new(text: text, error: true)
    end
  end
end
