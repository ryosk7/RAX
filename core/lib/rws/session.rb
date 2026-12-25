# frozen_string_literal: true

require "json"
require "tmpdir"
require "fileutils"
require "rws/version"
require "rws/analysis"
require "rws/snapshot"
require "rws/guest"
require "rws/edits"
require "rws/journal"
require "rws/limits"
require "rws/result"
require "rws/ruby_install"
require "rws/store"

module RWS
  # A project's Ruby session: the guest, its record in the store, and the turns. The session
  # that holds the project's lock owns it and journals every turn; any other is ephemeral and writes nothing
  # to the store. The guest's writes to the project are journaled by the box, one directory of
  # edits/ per box, and a turn's writes can be undone.
  class Session
    # What undo and reset return: a message and whether it is an error. A turn returns a Result.
    Reply = Data.define(:text, :error)

    EPHEMERAL_NOTE = "ephemeral session: another rws host owns this project's Ruby session; " \
                     "nothing from this one is kept"

    attr_reader :store, :limits, :turns

    def initialize(project:, home: Store.home, limits: nil, clock: -> { Time.now })
      @store = Store.new(home, project)
      @limits = limits || Limits.default
      @clock = clock
      @ruby = RubyInstall.current
      @mutex = Mutex.new
      @notes = []
      @guest = nil
      @ephemeral = !@store.lock!
      if @ephemeral
        @edits_root = File.realpath(Dir.mktmpdir("rws-ephemeral-"))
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
                                               rws_version: VERSION)
      end
    end

    def ephemeral? = @ephemeral

    # Evaluates code as the session's next turn and returns a Result.
    def run(code, timeout_s: nil)
      @mutex.synchronize { run_locked(code.to_s, timeout_s) }
    end

    # Kills the guest, archives the project's directory, and starts empty.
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
                                               rws_version: VERSION)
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

    # Puts back the files the latest turn with writes changed, as they were before it. Each call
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

    # The turns so far, the latest image of the session and the session's locals.
    def load_state(records)
      @turns = 0
      @codes = {}
      @locals = []
      @losses = []
      @snapshot_turn = nil
      @snapshot = nil
      @inventory = nil
      @edit_turns = []
      blobs = @journal ? @journal.blobs : (@store.exist? ? BlobStore.new(@store.path("blobs")) : nil)
      records.each do |r|
        case r["t"]
        when "turn_begin"
          @turns = [@turns, r["turn"].to_i].max
        when "turn_end"
          turn = r["turn"].to_i
          code = blobs.get(r["code_ref"]).force_encoding(Encoding::UTF_8)
          @codes[turn] = code
          @locals = Array(r["locals"])
          @losses = Array(r["losses"])
          @snapshot_turn = r["snapshot"] if r["snapshot"]
        when "turn_killed"
          @turns = [@turns, r["turn"].to_i].max
        when "turn_edits"
          @edit_turns << r.slice("turn", "dir", "from", "to")
        when "turn_undone"
          @edit_turns.reject! { _1["turn"] == r["turn"] }
        end
      end
      bytes = @store.read_snapshot(@snapshot_turn) if @snapshot_turn
      @snapshot = bytes && Snapshot.load(bytes)
      if @snapshot_turn && @snapshot.nil?
        @notes << Result::Note.new(kind: :image_missing, detail: @snapshot_turn)
      end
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

    # The project's knowledge directory, .rws: created when missing; anything but a real directory (a link
    # above all) stops the session, since the guest may write there.
    def knowledge_dir
      dir = File.join(@store.project, ".rws")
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

      @guest = start_guest
      load_knowledge
      restore(reason)
      @guest
    end

    def start_guest = Guest.start(spec)

    # Loads .rws/*.rb into a new guest, in name order, and notes what loaded and what failed. A load the guest does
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
        where = e["file"] ? ".rws/#{File.basename(e['file'].to_s)}#{e['line'] ? ":#{e['line']}" : ''}" : ".rws"
        "#{where}: #{e['error']}"
      end
      journal(:knowledge_load, loaded: loaded, errors: errors)
      @notes << Result::Note.new(kind: :knowledge_loaded, detail: loaded) unless loaded.empty?
      errors.each { @notes << Result::Note.new(kind: :knowledge_failed, detail: _1) }
    rescue Guest::Killed => e
      @notes << Result::Note.new(kind: :knowledge_stopped, detail: e.message)
      journal(:knowledge_load, loaded: [], errors: ["killed: #{e.message}"])
      @guest = start_guest
    end

    def stop_guest
      @guest&.kill
      @guest = nil
    end

    def restore(reason)
      boot_ms = @guest.boot["boot_ms"]
      if @snapshot.nil?
        journal(:guest_start, reason: reason, boot_ms: boot_ms, restore_ms: 0, failed: [])
        return
      end

      frame = { "t" => "restore", "snapshot" => [@snapshot.image].pack("m0"), "about" => @snapshot.about,
                "packs" => @snapshot.packs.map { |id, bytes| [id, [bytes].pack("m0")] } }
      reply = @guest.request(frame, timeout_ms: @limits.boot_ms)
      raise Guest::Killed.new("broken_frame", "expected restored") unless reply["t"] == "restored"

      @guest.take_output
      failed = Array(reply["failed"]).select { _1.is_a?(Hash) }
      @locals = Array(reply["locals"]).grep(String)
      journal(:guest_start, reason: reason, boot_ms: boot_ms, restore_ms: reply["ms"], failed: failed)
      inventory = reply["inventory"].is_a?(Hash) ? reply["inventory"] : {}
      @notes << Result::Note.new(kind: :restored, detail: {
        "turns" => @turns, "methods" => Array(inventory["methods"]).size, "modules" => Array(inventory["modules"]).size,
        "values" => Array(inventory["values"]).size, "ms" => reply["ms"], "failed" => failed, "losses" => @losses
      })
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
      notes = [Result::Note.new(kind: :ephemeral, detail: nil), *notes] if @ephemeral
      @notes = []
      notes
    end

    def run_locked(code, timeout_s)
      turn = @turns + 1
      file = format("turn-%04d.rb", turn)
      if (error = Analysis.syntax_error(code, @locals, file))
        return Result.new(turn: turn, status: "not_run", message: error, notes: take_notes)
      end

      begin
        ensure_guest(@restore_pending ? "restore" : "new")
      rescue ContainmentUnavailable => e
        return Result.new(status: "unavailable", message: "rws cannot run Ruby here: #{e.message}")
      rescue Guest::Killed => e
        stop_guest
        return Result.new(status: "unavailable",
                          message: "the Ruby guest could not start or restore the session (#{e.message}); if this " \
                                   "keeps happening, `rws reset` starts a new session and archives this one")
      end
      @restore_pending = false
      background = @guest.take_output
      background = nil if background.stdout.empty? && background.stderr.empty?
      soft = soft_ms(timeout_s)
      @turns = turn
      @codes[turn] = code
      journal(:turn_begin, turn: turn, code_ref: blob(code))
      frame = { "t" => "run", "turn" => turn, "code" => code, "soft_ms" => soft, "value_chars" => @limits.value_chars,
                "names" => Analysis.names(code, @locals).to_h.transform_keys(&:to_s),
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

    # The project paths this turn wrote, journaled as turn_edits: the file each changed, and the lines by like changes.
    # edited: what the guest says its `edit` calls did.
    def take_edits(turn, edited)
      return unless @edits_dir

      entries, lines = Edits.read(@edits_dir, @edits_lines)
      from = @edits_lines
      @edits_lines = lines
      return if entries.empty?

      unless @ephemeral
        record = { "turn" => turn, "dir" => @edits_dir.delete_prefix(@store.dir + "/"), "from" => from, "to" => lines }
        @edit_turns << record
        journal(:turn_edits, **record.transform_keys(&:to_sym))
      end
      Edits.changes(@store.project, @edits_dir, entries, edited)
    end

    SHOWN_GROUPS = 40

    def edit_notes(turn, edited = {})
      files, groups = take_edits(turn, edited)
      return [] if files.nil? || files.empty?

      detail = { "files" => files.map { |f| f.to_h.transform_keys(&:to_s).transform_values { _1.is_a?(String) ? utf8(_1) : _1 } } }
      detail["groups"] = groups.first(SHOWN_GROUPS).map do |g|
        { "from" => g.to && g.from, "to" => g.to, "places" => g.places.size, "files" => g.files,
          "at" => g.places.first.then { |p| { "path" => utf8(p.path), "line" => p.line, "removed" => p.removed.first(20), "added" => p.added.first(20),
                                              "more" => [p.removed.size - 20, 0].max + [p.added.size - 20, 0].max } } }
      end
      detail["more"] = groups.drop(SHOWN_GROUPS).sum { _1.places.size }
      [Result::Note.new(kind: :written, detail: detail)]
    end

    def finish(turn, code, reply, background)
      output = @guest.take_output
      stale = Array(reply["stale"]).select { _1.is_a?(Hash) }
      @notes << Result::Note.new(kind: :stale, detail: stale) unless stale.empty?
      @notes.concat(edit_notes(turn, reply["edited"].is_a?(Hash) ? reply["edited"] : {}))
      error = reply["error"].is_a?(Hash) ? reply["error"] : nil
      caret = error && caret_for(error)
      snapshot = taken_snapshot(reply)
      @locals = Array(reply["locals"]).grep(String)
      previous_losses = @losses.map { _1["name"] }
      @losses = Array(reply["losses"]).select { _1.is_a?(Hash) }
      new_losses = @losses.reject { previous_losses.include?(_1["name"]) }
      if snapshot
        @snapshot = snapshot
        @snapshot_turn = turn
        @store.write_snapshot(turn, snapshot.parts) unless @ephemeral
      end
      unless @ephemeral
        @journal.append_durable(
          :turn_end, turn: turn, status: reply["status"],
                     value_ref: blob(JSON.generate(reply["value"])), output_ref: blob(output_blob(output)),
                     error_ref: error && blob(JSON.generate(error)), changes_ref: blob(JSON.generate(reply["changes"])),
                     code_ref: blob(code), snapshot: snapshot ? turn : nil,
                     locals: @locals, losses: @losses, ms: json_ms(reply["ms"]), allocated: reply["allocated"].is_a?(Integer) ? reply["allocated"] : 0,
        )
        write_index(reply["inventory"])
      end
      error = error.slice("class", "message", "frames").merge("caret" => caret) if error
      Result.new(turn: turn, status: reply["status"], value: reply["value"].is_a?(Hash) ? reply["value"] : nil,
                 error: error, stdout: utf8(output.stdout), stderr: utf8(output.stderr), dropped: output.dropped,
                 background: background && utf8(background.stdout + background.stderr),
                 changes: reply["changes"].is_a?(Hash) ? reply["changes"] : {}, losses: new_losses,
                 warnings: Array(reply["warnings"]), ms: reply["ms"].is_a?(Hash) ? reply["ms"] : {}, notes: take_notes)
    end

    # The image, and the packs: the guest sends only those the host does not have yet.
    def taken_snapshot(reply)
      return nil unless reply["snapshot"].is_a?(String)

      packs = Array(reply["packs"]).to_h do |id, bytes|
        [id, bytes ? bytes.unpack1("m0") : @snapshot&.packs&.fetch(id, nil)]
      end
      return nil if packs.any? { |_, bytes| bytes.nil? } # a pack that nobody has: the last snapshot stays the good one

      Snapshot.new(image: reply["snapshot"].unpack1("m0"), packs: packs, about: reply["about"].is_a?(String) ? reply["about"] : nil)
    end

    def json_ms(ms)
      return {} unless ms.is_a?(Hash)

      ms.slice("ruby", "snapshot").select { |_, v| v.is_a?(Numeric) }.transform_values(&:to_f)
    end

    def output_blob(output) = JSON.generate("stdout" => utf8(output.stdout), "stderr" => utf8(output.stderr),
                                            "dropped" => output.dropped)

    def utf8(bytes) = bytes.dup.force_encoding("UTF-8").scrub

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
        "shapes" => clean_list(inventory["shapes"], %w[name text]),
        "losses" => clean_list(@losses, %w[name reason]),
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
        notes << Result::Note.new(kind: :restart_failed, detail: e.message)
      end
      Result.new(turn: turn, status: "killed", limit: limit, previous: turn - 1, stdout: utf8(output.stdout),
                 stderr: utf8(output.stderr), dropped: output.dropped, notes: notes, restart_notes: take_notes)
    end
  end
end
