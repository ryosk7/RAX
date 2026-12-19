# frozen_string_literal: true

require "fileutils"

module Rax
  # `rax setup codex` (D-0026): what an agent needs to reach the session from its shell. One rule lets `rax ruby` run
  # outside the agent's own sandbox (the box is the boundary, as for the MCP server, which runs outside it too),
  # and a few lines in AGENTS.md say what it is for. Both are rewritten in place when run again.
  module Setup
    BIN = File.expand_path("../../../bin/rax", __dir__)
    BEGIN_MARK = "<!-- rax: begin -->"
    END_MARK = "<!-- rax: end -->"

    GUIDE = <<~MD
      ## Ruby session (RAX)

      `rax ruby -e 'CODE'` runs Ruby in this project's persistent CRuby session; locals, methods and classes stay for
      later calls. The working directory is the project: read and edit its files with File, Dir and Prism (`.git` is
      read-only), and `rax undo` puts the latest call's writes back. Use it instead of a shell pipeline when a task
      reads, counts, ranks or edits across many files: do the whole task in one call and print only the result. It
      has no network and starts no processes.
    MD

    module_function

    def codex(home: ENV["CODEX_HOME"].to_s.empty? ? File.join(Dir.home, ".codex") : ENV["CODEX_HOME"], out: $stdout)
      rules = File.join(home, "rules", "rax.rules")
      FileUtils.mkdir_p(File.dirname(rules))
      File.write(rules, "# Written by rax setup codex: `rax ruby` runs outside Codex's sandbox; the box contains it.\n" \
                        "prefix_rule(pattern = [[\"rax\", #{BIN.dump}], [\"ruby\", \"undo\"]], decision = \"allow\")\n")
      agents = File.join(home, "AGENTS.md")
      write_guide(agents)
      out.puts("wrote #{rules}\nwrote the RAX section of #{agents}")
      out.puts("put #{File.dirname(BIN)} on PATH so that `rax` is found") unless on_path?
      0
    end

    def write_guide(path)
      text = File.exist?(path) ? File.read(path) : ""
      block = "#{BEGIN_MARK}\n#{GUIDE}#{END_MARK}\n"
      text = if text.include?(BEGIN_MARK) && text.include?(END_MARK)
               text.sub(/#{Regexp.escape(BEGIN_MARK)}.*?#{Regexp.escape(END_MARK)}\n?/m) { block }
             else
               [text.empty? || text.end_with?("\n\n") ? text : "#{text.chomp}\n\n", block].join
             end
      File.write(path, text)
    end

    def on_path?
      ENV["PATH"].to_s.split(File::PATH_SEPARATOR).any? { File.expand_path(_1) == File.dirname(BIN) }
    end
  end
end
