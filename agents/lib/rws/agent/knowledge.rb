# frozen_string_literal: true

require "rws/terminal"

module RWS
  module Agent
    # The project's knowledge files, .rws/*.rb (D-0021), as the model is told about them at session start: each name
    # with the file's first comment line, so it uses what is there instead of redoing it.
    module Knowledge
      MAX_FILES = 20

      module_function

      def files(project)
        dir = File.join(project, ".rws")
        return [] unless File.lstat(dir).directory?

        Dir.glob("*.rb", base: dir).sort.select { File.lstat(File.join(dir, _1)).file? }
      rescue SystemCallError
        []
      end

      # The first comment line of a file (after any magic comments), or nil.
      def summary(path)
        File.foreach(path).first(20).each do |line|
          text = line.strip
          next if text.empty? || text.match?(/\A#\s*(frozen_string_literal|encoding|coding):/)
          return text.start_with?("#") ? Terminal.sanitize(text.sub(/\A#+\s*/, ""))[0, 160] : nil
        end
        nil
      rescue SystemCallError, ArgumentError
        nil
      end

      def note(project)
        names = files(project)
        return nil if names.empty?

        lines = names.first(MAX_FILES).map do |name|
          about = summary(File.join(project, ".rws", name))
          "- .rws/#{Terminal.sanitize(name)}#{about ? ": #{about}" : ''}"
        end
        lines << "- and #{names.size - MAX_FILES} more" if names.size > MAX_FILES
        "This project's .rws already holds Ruby knowledge, loaded into the session `rws ruby` reaches:\n" \
          "#{lines.join("\n")}\nUse it where it fits instead of redoing the work."
      end
    end
  end
end
