# frozen_string_literal: true

require "rws/terminal"
require "rws/session"

module RWS
  module Agent
    # The text `rws` prints for one turn, made from the session's Result (the session
    # returns data, and what an agent's model reads is made here): plain and short, in a fixed order, with empty
    # sections left out. Every string that came from the guest is shown as data (Terminal.sanitize).
    module Observation
      Output = Data.define(:stdout, :stderr, :dropped)

      module_function

      # The whole text for a Result, with the output cut to the limits.
      def render(result, limits)
        notes = result.notes.map { note(_1) }
        case result.status
        when "unavailable" then result.message.to_s
        when "not_run" then syntax_error(turn: result.turn, text: result.message, notes: notes)
        when "killed"
          text = killed(turn: result.turn, limit: result.limit, output: output(result), limits: limits,
                        previous: result.previous, notes: notes)
          later = result.restart_notes.map { note(_1) }
          later.empty? ? text : "#{text}\n#{later.join("\n")}"
        else
          reply = { "turn" => result.turn, "status" => result.status, "ms" => result.ms, "value" => result.value,
                    "error" => result.error, "changes" => result.changes, "losses" => result.losses,
                    "warnings" => result.warnings }
          background = result.background && Output.new(stdout: result.background, stderr: "", dropped: 0)
          turn(reply: reply, output: output(result), caret: result.error&.fetch("caret", nil), limits: limits,
               notes: notes, background: background)
        end
      end

      def output(result) = Output.new(stdout: result.stdout, stderr: result.stderr, dropped: result.dropped)

      # The line for one of the session's notes (Result::Note).
      def note(note)
        d = note.detail
        case note.kind
        when :ephemeral then Session::EPHEMERAL_NOTE
        when :knowledge_loaded then "loaded .rws: #{Array(d).join(', ')}"
        when :knowledge_failed then "not loaded: #{d}"
        when :knowledge_stopped then ".rws was not loaded: the guest was stopped while loading it (#{d})"
        when :restored
          restored(turns: d["turns"], methods: d["methods"], modules: d["modules"], values: d["values"], ms: d["ms"],
                   failed: d["failed"], losses: d["losses"])
        when :image_missing then "the image of turn #{d} is missing: nothing from the session's turns was restored"
        when :written then written(d)
        when :stale then stale(d)
        when :restart_failed then "the guest could not be restarted: #{d}"
        else clean(d)
        end
      end

      def clean(text) = Terminal.sanitize(text.to_s)

      FILES = 12 # named one by one; of more, the counts and the first few
      DIFF_CHARS = 2000
      LINE_CHARS = 160
      DIFF_LINES = 6 # of one change

      # The files written, then the lines changed: a change made in many places once, with how many.
      def written(detail)
        files = Array(detail["files"])
        lines = ["files written: #{files.size > FILES ? many_files(files) : files.map { clean(_1['text']) }.join(', ')}"]
        left = detail["more"].to_i
        room = DIFF_CHARS
        Array(detail["groups"]).each do |g|
          text = group(g)
          room -= text.size
          room.negative? ? left += g["places"] : lines << text
        end
        lines << "... and #{left} more #{left == 1 ? 'change' : 'changes'}" if left.positive?
        lines.join("\n")
      end

      def many_files(files)
        kinds = files.group_by { _1["kind"] }.map do |kind, list|
          counts = [["+", "added"], ["-", "removed"]].filter_map { |sign, key| (n = list.sum { _1[key] }).positive? && "#{sign}#{n}" }
          "#{list.size} #{kind}#{counts.empty? ? '' : " (#{counts.join(' ')})"}"
        end
        "#{kinds.join(', ')}: #{files.first(5).map { clean(_1['path']) }.join(', ')} and #{files.size - 5} more"
      end

      def group(group)
        at = group["at"]
        place = "#{clean(at['path'])}:#{at['line']}"
        head = place
        if group["places"] > 1
          change = group["to"] ? " #{cut(group['from'].inspect)} -> #{cut(group['to'].inspect)}" : ""
          head = "#{group['places']} times in #{group['files']} #{group['files'] == 1 ? 'file' : 'files'}#{change}, first #{place}"
        end
        body = [["-", at["removed"]], ["+", at["added"]]].flat_map do |sign, list|
          shown = list.first(DIFF_LINES).map { "  #{sign} #{cut(_1)}" }
          list.size > DIFF_LINES ? [*shown, "  #{sign} ..."] : shown
        end
        [head, *body].join("\n")
      end

      def cut(text)
        text = clean(text)
        text.size > LINE_CHARS ? "#{text[0, LINE_CHARS]}..." : text
      end

      def stale(list)
        list.map do |v|
          files = Array(v["files"]).map { clean(_1) }.join(", ")
          more = v["more"].to_i.positive? ? " and #{v['more']} more files" : ""
          "#{clean(v['name'])} is older than what it was made from: #{files}#{more} changed since"
        end.join("\n")
      end

      def ms(value)
        return "? ms" unless value.is_a?(Numeric)

        value < 10 ? "#{value.round(1)} ms" : "#{value.round} ms"
      end

      def value_line(value, limit)
        return nil unless value.is_a?(Hash)

        words = [value["class"], value["size"]].compact.map { clean(_1) }
        words << "first #{limit} chars shown" if value["truncated"]
        "=> #{clean(value['text'])}#{words.empty? ? '' : " (#{words.join(', ')})"}"
      end

      # The output cut to its first and last lines within limit characters, with what was left out counted.
      def output_section(name, bytes, limit, dropped: 0)
        text = clean(bytes)
        return nil if text.empty? && dropped.zero?

        lines = text.lines
        head = "#{name} (#{lines.size} line#{lines.size == 1 ? '' : 's'}):"
        body =
          if text.size <= limit
            text.chomp
          else
            half = limit / 2
            first = take_lines(lines, half)
            last = take_lines(lines.reverse, half).reverse
            omitted = lines.size - first.size - last.size
            [*first.map(&:chomp), "... #{omitted} lines, #{text.size - (first + last).sum(&:size)} chars left out ...",
             *last.map(&:chomp)].join("\n")
          end
        body += "\n... #{dropped} more bytes were not kept" if dropped.positive?
        "#{head}\n#{body}"
      end

      def take_lines(lines, budget)
        taken = []
        used = 0
        lines.each do |l|
          piece = l.size > budget ? l[0, budget] + "...\n" : l
          break if used + piece.size > budget && !taken.empty?

          taken << piece
          used += piece.size
          break if used >= budget
        end
        taken
      end

      def changes_lines(changes, losses)
        out = []
        return out unless changes.is_a?(Hash)

        defined = Array(changes["defined"]).filter_map do |d|
          next unless d.is_a?(Hash)

          if d["kind"] then "#{clean(d['kind'])} #{clean(d['name'])}"
          else "#{clean(d['name'])}/#{d['arity']}#{d['at'] ? " (#{clean(d['at'])})" : ''}"
          end
        end
        out << "defined: #{defined.join(', ')}" unless defined.empty?
        %w[assigned changed].each do |key|
          values = Array(changes[key]).filter_map do |a|
            next unless a.is_a?(Hash)

            "#{clean(a['name'])} (#{[a['class'], a['size']].compact.map { clean(_1) }.join(', ')})"
          end
          out << "#{key}: #{values.join(', ')}" unless values.empty?
        end
        Array(changes["shapes"]).each { |s| out << "#{Array(s['names']).map { clean(_1) }.join(', ')}: #{clean(s['text'])}" }
        removed = Array(changes["removed"]).map { clean(_1) }
        out << "removed: #{removed.join(', ')}" unless removed.empty?
        lost = Array(losses).filter_map { |l| l.is_a?(Hash) && "#{clean(l['name'])} (#{clean(l['reason'])})" }
        out << "not kept across restarts: #{lost.join(', ')}" unless lost.empty?
        out
      end

      # The error block: the class and the message's first line, the location, the caret, the rest of the
      # message (did_you_mean's suggestions), and the outer turn frames.
      def error_lines(error, caret)
        return [] unless error.is_a?(Hash)

        klass = clean(error["class"])
        message = clean(error["message"]).sub(/ \(#{Regexp.escape(klass)}\)$/, "")
        first, *rest = message.lines.map(&:chomp)
        frames = Array(error["frames"]).map { clean(_1) }.select { _1.start_with?("turn-") }
        out = ["#{klass}: #{first}"]
        out << frames.first.sub(/:in .*\z/, "") unless frames.empty?
        out << caret if caret
        out.concat(rest.reject(&:empty?))
        at = ->(f) { f.sub(/:in .*\z/, "") }
        frames.each_cons(2).reject { |a, b| at.(a) == at.(b) }.map(&:last).first(8).each { out << "  from #{_1}" }
        out
      end

      # Everything for one finished turn. reply is the guest's result frame; output is the Guest::Output.
      def turn(reply:, output:, caret:, limits:, notes: [], background: nil)
        status = reply["status"]
        lines = [*notes]
        lines << "turn #{reply['turn']} #{status} in #{ms(reply.dig('ms', 'ruby'))}"
        if status == "ok"
          lines << value_line(reply["value"], limits.value_chars)
        else
          lines.concat(error_lines(reply["error"], caret))
          lines << "changes made before the #{status == 'timeout' ? 'timeout' : 'error'} are kept" if changes?(reply)
        end
        lines << output_section("background output", background.stdout + background.stderr, limits.output_chars / 4) if background
        lines << output_section("stdout", output.stdout, limits.output_chars, dropped: output.dropped)
        lines << output_section("stderr", output.stderr, limits.output_chars / 2)
        lines.concat(changes_lines(reply["changes"], reply["losses"]))
        warnings = Array(reply["warnings"]).map { clean(_1).chomp }
        lines << "warnings:\n#{warnings.first(10).join("\n")}" unless warnings.empty?
        snap = reply.dig("ms", "snapshot")
        lines << "saving the session took #{ms(snap)}" if snap.is_a?(Numeric) && snap > 100
        lines.compact.join("\n")
      end

      def changes?(reply)
        c = reply["changes"]
        c.is_a?(Hash) && %w[defined assigned changed removed].any? { !Array(c[_1]).empty? }
      end

      LIMIT_WORDS = {
        "hard_clock" => "it passed the hard time limit", "cpu" => "it used up its CPU time",
        "memory" => "it allocated past the memory limit", "broken_frame" => "the driver broke the protocol",
        "died" => "the guest failed",
      }.freeze

      def killed(turn:, limit:, output:, limits:, previous:, notes: [])
        lines = [*notes]
        lines << "turn #{turn} killed: #{LIMIT_WORDS.fetch(limit, limit)}"
        lines << "the turn's changes are lost; the session was restored to the end of turn #{previous}" if previous.positive?
        lines << "the turn's changes are lost; the session is empty" unless previous.positive?
        lines << output_section("stdout", output.stdout, limits.output_chars, dropped: output.dropped)
        lines << output_section("stderr", output.stderr, limits.output_chars / 2)
        lines.compact.join("\n")
      end

      def syntax_error(turn:, text:, notes: [])
        [*notes, "turn #{turn} not run: syntax error", clean(text)].join("\n")
      end

      # The line after a restore.
      def restored(turns:, methods:, modules:, values:, ms:, failed:, losses:)
        lines = ["restored session: #{turns} turns, #{methods} methods, #{modules} modules, #{values} values (#{ms(ms)})"]
        missing = Array(losses).map { "#{clean(_1['name'])} (not kept)" } +
                  Array(failed).map { "#{clean(_1['what'])} (#{clean(_1['error'])})" }
        lines << "not restored: #{missing.join(', ')}" unless missing.empty?
        lines.join("\n")
      end
    end
  end
end
