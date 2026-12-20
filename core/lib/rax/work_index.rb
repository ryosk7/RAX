# frozen_string_literal: true

require "rax/work"
require "rax/terminal"

module Rax
  module Work
    # The index a new context receives (rax-memory.md 5): computed from the record, never written by a model, and
    # capped. It covers one piece of work: the steps of the agent session that asked for it, or, for a session with
    # none yet (after /clear), the latest session that has steps.
    module Index
      CAP_BYTES = 17_500 # about 5,000 tokens of English, 6,000 of Japanese
      PROMPT_CHARS = 1_500
      LAST_STEPS = 20

      module_function

      # The index as text, or "" when there is no record for the work.
      def text(log, session: nil, cap: CAP_BYTES)
        steps = work_steps(log.steps, session)
        return "" if steps.empty?

        head = "RAX recorded this work as it happened: #{steps.size} steps since #{steps.first['at']}. What follows " \
               "is computed from that record, not a summary. The record has every prompt, tool input and output: " \
               "`rax work show ID` prints a step, `rax work find 'regexp'` searches them, and in `rax ruby`, " \
               "`Work[ID].output` reads a step inside the project."
        prompts = steps.select { _1["kind"] == "prompt" }.map { prompt_line(log, _1) }
        files = changed_files(log, steps)
        last = steps.last(LAST_STEPS).map { step_line(_1) }
        fit(head, prompts, files, last, cap)
      end

      def work_steps(all, session)
        ids = all.map { _1["session"] }
        session = nil unless session && ids.include?(session)
        session ||= all.reverse.find { _1["kind"] == "prompt" || _1["kind"] == "tool" }&.dig("session")
        session ? all.select { _1["session"] == session } : []
      end

      def prompt_line(log, step)
        text = clean(log.text(step, "text"), multiline: true)
        text = "#{text[0, PROMPT_CHARS]} (cut: rax work show #{step['id']})" if text.size > PROMPT_CHARS
        "[#{step['id']}] #{text}"
      end

      # Paths the work wrote: with Write and Edit, and with `rax ruby` (its reply lists "files written").
      def changed_files(log, steps)
        changes = Hash.new { |h, k| h[k] = [] }
        steps.each do |s|
          next unless s["kind"] == "tool" && !s["error"]

          if WRITE_TOOLS.include?(s["tool"])
            changes[s["target"]] << s["id"]
          elsif s["tool"] == "Bash" && s["target"].match?(/\brax ruby\b/)
            log.text(s, "out").scan(/^files written: (.+)$/).flatten.each do |list|
              list.split(", ").each { changes[clean(_1)] << s["id"] }
            end
          end
        end
        changes.map { |path, ids| "#{path} (steps #{ids.last(5).join(', ')}#{ids.size > 5 ? ', ...' : ''})" }
      end

      def step_line(s)
        what = case s["kind"]
               when "prompt" then "the person's prompt"
               when "tool" then "#{s['tool']} #{s['target']} -> #{s['bytes']} bytes#{s['error'] ? ', failed' : ''}"
               when "compact" then "the context was compacted (#{s['trigger']})"
               when "compacted" then "compaction summary"
               else s["kind"].to_s
               end
        "[#{s['id']}] #{clean(what)}"
      end

      # The parts in order, within cap: the first and the newest prompts are kept longest; older prompts, then
      # older steps, go first.
      def fit(head, prompts, files, last, cap)
        prompts = prompts.dup
        files = files.dup
        last = last.dup
        loop do
          text = render(head, prompts, files, last)
          return text if text.bytesize <= cap

          if prompts.size > 2 then prompts.delete_at(1)
          elsif last.size > 5 then last.shift
          elsif files.size > 10 then files.shift
          elsif prompts.any? { _1.size > 400 } then prompts.map! { _1.size > 400 ? "#{_1[0, 400]} (cut)" : _1 }
          elsif prompts.size > 1 then prompts.shift
          else return text.byteslice(0, cap).scrub("")
          end
        end
      end

      def render(head, prompts, files, last)
        parts = [head]
        parts << "The person asked (verbatim, oldest first):\n#{prompts.join("\n")}" unless prompts.empty?
        parts << "Files the work changed:\n#{files.map { "- #{_1}" }.join("\n")}" unless files.empty?
        parts << "Last steps:\n#{last.join("\n")}" unless last.empty?
        parts.join("\n\n") + "\n"
      end

      def clean(text, multiline: false)
        text = Terminal.sanitize(text.to_s)
        multiline ? text.strip : text.gsub(/\s+/, " ").strip
      end
    end
  end
end
