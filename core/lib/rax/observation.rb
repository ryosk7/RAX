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

    def self.render(keys:, turn:, attempt:, outcome:, changes: [], effects: [])
      k = Keyed.observation_tag(keys, turn: turn, attempt: attempt)
      attributes = %(n="#{Integer(turn)}" status="#{outcome.status}" steps="#{Integer(outcome.steps)}" ) +
                   %(effects="#{Integer(outcome.effects)}")
      attributes += %( finished="true") if outcome.finished
      out = +"<turn #{attributes} k=\"#{k}\">\n"
      if outcome.status == :ok
        value, cut = cut(Script::Display.inspect(outcome.value, max_bytes: VALUE_BYTES + 1, truncate: true), VALUE_BYTES)
        out << "<value#{cut ? ' truncated="true"' : ""}>#{escape(value)}</value>\n"
      else
        error, cut = cut(outcome.error.to_s, ERROR_BYTES)
        out << "<error#{cut ? ' truncated="true"' : ""}>\n#{escape(error.chomp)}\n</error>\n"
      end
      output, cut = cut(outcome.output.to_s, OUTPUT_BYTES)
      truncated = cut || outcome.output_truncated
      out << "<output truncated=\"#{truncated}\">#{escape(output)}</output>\n"
      out << section("changes", changes.map { |change| change_line(change) })
      out << section("effects", effects.map { |e| [e.seq, e.name, e.status, e.note].compact.join(" ") })
      out << "</turn k=\"#{k}\">"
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

    private_class_method :change_line, :section, :cut, :escape
  end
end
