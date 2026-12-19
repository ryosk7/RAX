# frozen_string_literal: true

require "rax/terminal"

module Rax
  # The text the ruby tool returns for one turn (design 7.4, 7.5): plain and short, in a fixed order, with
  # empty sections left out. Every string that came from the guest is shown as data (Terminal.sanitize).
  module Observation
    module_function

    def clean(text) = Terminal.sanitize(text.to_s)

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

    # The line after a restore (design 8.5).
    def restored(turns:, definitions:, values:, ms:, failed:, dropped:, losses:)
      lines = ["restored session: #{turns} turns, #{definitions} definitions, #{values} values (#{ms(ms)})"]
      missing = Array(losses).map { "#{clean(_1['name'])} (not dumpable)" } +
                Array(dropped).map { "#{clean(_1['name'])} (#{clean(_1['reason'])})" } +
                Array(failed).map { clean(_1["error"]) }
      lines << "not restored: #{missing.join(', ')}" unless missing.empty?
      lines.join("\n")
    end
  end
end
