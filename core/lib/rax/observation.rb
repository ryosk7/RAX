# frozen_string_literal: true

require "rax/keyed"
require "rax/script"

module Rax
  # The observation of a turn: the one user message the model gets back
  # (design 6.4), rendered only from what the turn produced and the
  # journal recorded. Every text a snippet could shape has < and &
  # escaped, and the frame tags carry a keyed tag the snippet cannot
  # compute, so printed text cannot forge a frame.
  module Observation
    # One effect of the turn as the journal has it: its sequence number,
    # "target.method" (the capability's name), status and a note such as the
    # rule of a denial.
    EffectLine = Data.define(:seq, :name, :status, :note)

    VALUE_BYTES = 2_000
    ERROR_BYTES = 2_000
    OUTPUT_BYTES = 8_000
    LINE_BYTES = 200
    MAX_LINES = 50

    MARKS = { added: "+", changed: "~", unknown: "?", removed: "-", function_added: "+ def",
              function_changed: "~ def" }.freeze

    # What an observation shows of a turn, as the journal keeps it (design
    # 6.4): status (a Symbol), steps, effects (a count), finished, shown
    # (the value's text, for :ok) or error, output, output_truncated and the
    # change lines.
    Parts = Data.define(:status, :steps, :effects, :finished, :shown, :error, :output, :output_truncated, :changes)

    def self.render(keys:, turn:, attempt:, outcome:, changes: [], effects: [], note: nil)
      render_parts(keys: keys, turn: turn, attempt: attempt, parts: parts(outcome, changes), effects: effects, note: note)
    end

    def self.parts(outcome, changes)
      shown = outcome.status == :ok ? shown(outcome.value) : nil
      Parts.new(status: outcome.status, steps: outcome.steps, effects: outcome.effects, finished: outcome.finished,
                shown: shown, error: outcome.status == :ok ? nil : outcome.error.to_s, output: outcome.output.to_s,
                output_truncated: outcome.output_truncated, changes: changes.map { |change| change_line(change) })
    end

    # The value's text as an observation shows it (one byte over the cap
    # when it is cut, so render can mark it).
    def self.shown(value)
      Script::Display.inspect(value, max_bytes: VALUE_BYTES + 1, truncate: true)
    end

    def self.render_parts(keys:, turn:, attempt:, parts:, effects: [], note: nil)
      k = Keyed.observation_tag(keys, turn: turn, attempt: attempt)
      attributes = %(n="#{Integer(turn)}" status="#{parts.status}" steps="#{Integer(parts.steps)}" ) +
                   %(effects="#{Integer(parts.effects)}")
      attributes += %( finished="true") if parts.finished
      out = +"<turn #{attributes} k=\"#{k}\">\n"
      if parts.status == :ok
        value, cut = cut(parts.shown.to_s, VALUE_BYTES)
        out << "<value#{cut ? ' truncated="true"' : ""}>#{escape(value)}</value>\n"
      else
        error, cut = cut(parts.error.to_s, ERROR_BYTES)
        out << "<error#{cut ? ' truncated="true"' : ""}>\n#{escape(error.chomp)}\n</error>\n"
      end
      output, cut = cut(parts.output, OUTPUT_BYTES)
      truncated = cut || parts.output_truncated
      out << "<output truncated=\"#{truncated}\">#{escape(output)}</output>\n"
      out << section("changes", parts.changes)
      out << section("effects", effects.map { |e| [e.seq, e.name, e.status, e.note].compact.join(" ") })
      out << "</turn k=\"#{k}\">"
      note ? "#{out}\n#{escape(note)}" : out
    end

    def self.change_line(change)
      mark = MARKS.fetch(change.kind)
      case change.kind
      when :changed then "#{mark} #{change.name} : #{change.before} -> #{change.after}"
      when :unknown then "#{mark} #{change.name} : (too large to compare) #{change.after}"
      when :removed then "#{mark} #{change.name}"
      when :function_added, :function_changed then "#{mark} #{change.after}"
      else "#{mark} #{change.name} : #{change.after}"
      end
    end

    def self.section(name, lines)
      shown = lines.first(MAX_LINES).map { |line| escape(cut(line.to_s.tr("\n", " "), LINE_BYTES)[0]) }
      shown << "(#{lines.length - MAX_LINES} more)" if lines.length > MAX_LINES
      body = shown.empty? ? "" : "#{shown.join("\n")}\n"
      "<#{name}>\n#{body}</#{name}>\n"
    end

    # text cut at bytes on a character boundary, and whether it was cut.
    def self.cut(text, bytes)
      return [text, false] if text.bytesize <= bytes

      [text.byteslice(0, bytes).scrub(""), true]
    end

    def self.escape(text)
      text.gsub("&", "&amp;").gsub("<", "&lt;")
    end

    private_class_method :section, :cut, :escape
  end
end
