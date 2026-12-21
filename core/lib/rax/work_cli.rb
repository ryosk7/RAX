# frozen_string_literal: true

require "rax/work_index"
require "rax/terminal"

module Rax
  # `rax work`: the record of the work, read from the agent's shell (rax-memory.md 4). It reads the store directly and
  # starts no host and no guest; what it prints, the agent's tools returned before.
  module WorkCLI
    LIST = 30
    FIND = 50

    module_function

    def main(args, dir: Dir.pwd, home: Store.home, out: $stdout)
      log = Work::Log.new(Store.new(home, Store.project_root(dir)))
      case args
      in [] | ["list"] then list(log, LIST, out)
      in ["list", n] if n.match?(/\A\d+\z/) then list(log, Integer(n), out)
      in ["show", id] if id.match?(/\A\d+\z/) then show(log, Integer(id), out)
      in ["find", pattern] then find(log, pattern, out)
      in ["off"] then switch(log, true, out)
      in ["on"] then switch(log, false, out)
      else
        $stderr.write("usage: rax work [list [N]|show ID|find REGEXP|off|on]\n")
        2
      end
    end

    def list(log, count, out)
      steps = log.steps
      return say(out, "no work is recorded for this project#{log.off? ? ' (recording is off)' : ''}") if steps.empty?

      steps.last(count).each { out.puts(Work::Index.step_line(_1)) }
      0
    end

    def show(log, id, out)
      step = log.steps.find { _1["id"] == id } or return say(out, "no step #{id}", 1)

      out.puts("[#{id}] #{step['at']} #{Work::Index.step_line(step).sub(/\A\[\d+\] /, '')}")
      case step["kind"]
      when "tool"
        out.puts("input: #{clean(log.text(step, 'in'))}")
        out.puts("output:#{step['out_cut'] ? ' (cut at 8 MB)' : ''}")
        out.puts(clean(log.text(step, "out")))
      else
        out.puts(clean(log.text(step, "text")))
      end
      0
    end

    def find(log, pattern, out)
      re = Regexp.new(pattern)
      shown = 0
      log.steps.each do |step|
        texts = step["kind"] == "tool" ? [log.text(step, "in"), log.text(step, "out")] : [log.text(step, "text")]
        hits = texts.flat_map { _1.each_line.select { |l| l.match?(re) } }
        next if hits.empty?

        out.puts(Work::Index.step_line(step))
        hits.first(3).each { out.puts("  #{clean(_1.strip)[0, 200]}") }
        out.puts("  (#{hits.size - 3} more lines)") if hits.size > 3
        shown += 1
        break out.puts("(stopped at #{FIND} steps; narrow the pattern)") if shown >= FIND
      end
      shown.zero? ? say(out, "no step matches") : 0
    rescue RegexpError => e
      say(out, "not a regexp: #{e.message}", 2)
    end

    def switch(log, off, out)
      log.off!(off)
      say(out, off ? "recording of the work is off for this project" : "recording of the work is on for this project")
    end

    def say(out, text, status = 0)
      out.puts(text)
      status
    end

    def clean(text) = Terminal.sanitize(text)
  end
end
