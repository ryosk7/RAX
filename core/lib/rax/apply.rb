# frozen_string_literal: true

require "fileutils"

module Rax
  # Bringing a run's results back into the project (D-0020). The guest stages files under SCRATCH/out/<path> and
  # lists deletions in SCRATCH/out.delete; the host checks every path, shows the changes, and writes them into the
  # project only after the person approves. The guest never writes the project itself (D-0017).
  module Apply
    class Refused < StandardError; end

    # kind: :add, :change or :delete; text is the new content (nil for a delete); old is the current content.
    Change = Data.define(:kind, :path, :text, :old)

    MAX_FILE_BYTES = 16 << 20
    MAX_FILES = 1000

    # The changes staged in scratch, checked against the project. Raises Refused on any unsafe path.
    def self.plan(project:, scratch:)
      project = File.realpath(project)
      out = File.join(scratch, "out")
      changes = []
      if kind(out) == :directory
        staged(out).each do |rel|
          target = target_path(project, rel)
          text = File.binread(File.join(out, rel))
          old = File.file?(target) ? File.binread(target) : nil
          next if old == text

          changes << Change.new(kind: old ? :change : :add, path: rel, text: text, old: old)
        end
      elsif kind(out)
        raise Refused, "SCRATCH/out is not a directory"
      end
      deletions(scratch).each do |rel|
        target = target_path(project, rel)
        raise Refused, "#{rel}: the file to delete is not in the project" unless File.lstat(target).file?
        raise Refused, "#{rel}: staged both for writing and for deleting" if changes.any? { _1.path == rel }

        changes << Change.new(kind: :delete, path: rel, text: nil, old: File.binread(target))
      rescue Errno::ENOENT
        raise Refused, "#{rel}: the file to delete is not in the project"
      end
      raise Refused, "more than #{MAX_FILES} changes" if changes.size > MAX_FILES

      changes
    end

    # :directory, :file, another lstat ftype as a Symbol, or nil when nothing is there.
    def self.kind(path)
      File.lstat(path).ftype.to_sym
    rescue Errno::ENOENT
      nil
    end

    # Regular files under out, relative; a link or any other kind of file is refused.
    def self.staged(out)
      Dir.glob("**/*", File::FNM_DOTMATCH, base: out).sort.filter_map do |rel|
        next if [".", ".."].include?(File.basename(rel))

        st = File.lstat(File.join(out, rel))
        next if st.directory?
        raise Refused, "#{rel}: only regular files can be staged" unless st.file?
        raise Refused, "#{rel}: larger than #{MAX_FILE_BYTES} bytes" if st.size > MAX_FILE_BYTES

        rel
      end
    end

    def self.deletions(scratch)
      path = File.join(scratch, "out.delete")
      return [] if kind(path).nil?
      raise Refused, "SCRATCH/out.delete is not a regular file" unless kind(path) == :file

      File.readlines(path, chomp: true).map(&:strip).reject(&:empty?).uniq
    end

    # The absolute path in the project for rel, refusing what leaves the project, goes through a link or touches .git.
    def self.target_path(project, rel)
      parts = rel.split("/")
      if rel.start_with?("/") || parts.empty? || parts.any? { [".", "..", ""].include?(_1) }
        raise Refused, "#{rel}: not a plain relative path"
      end
      raise Refused, "#{rel}: .git is never changed" if parts.first == ".git"

      dir = project
      parts[0..-2].each do |part|
        dir = File.join(dir, part)
        st = File.lstat(dir)
        raise Refused, "#{rel}: goes through #{dir}, which is not a directory" unless st.directory?
      rescue Errno::ENOENT
        break
      end
      target = File.join(project, rel)
      raise Refused, "#{rel}: the project's file is a link" if File.symlink?(target)

      target
    end

    def self.summary(changes)
      changes.map do |c|
        case c.kind
        when :add then "add     #{c.path} (#{c.text.lines.count} lines)"
        when :change then "change  #{c.path} (#{c.old.lines.count} -> #{c.text.lines.count} lines)"
        when :delete then "delete  #{c.path}"
        end
      end.join("\n")
    end

    # Writes the changes (atomically, file by file) and clears what was staged.
    def self.apply!(project:, scratch:, changes:)
      project = File.realpath(project)
      changes.each do |c|
        target = target_path(project, c.path)
        if c.kind == :delete
          File.delete(target)
        else
          FileUtils.mkdir_p(File.dirname(target))
          tmp = "#{target}.rax-#{Process.pid}"
          File.binwrite(tmp, c.text)
          File.chmod(File.stat(target).mode & 0o7777, tmp) if File.file?(target)
          File.rename(tmp, target)
        end
      end
      FileUtils.rm_rf(File.join(scratch, "out"))
      FileUtils.rm_f(File.join(scratch, "out.delete"))
    end

    # Asks the person on a terminal; yes is approval given in advance. Returns whether the changes were applied.
    def self.confirm_and_apply(project:, scratch:, yes:, input: $stdin, output: $stderr)
      changes = plan(project: project, scratch: scratch)
      return false if changes.empty?

      output.puts("--- changes staged for #{project}\n#{summary(changes)}")
      approved = yes || (input.tty? && ask(input, output))
      if approved
        apply!(project: project, scratch: scratch, changes: changes)
        output.puts("--- applied #{changes.size} changes")
      else
        output.puts("--- not applied; the staged files are in #{File.join(scratch, 'out')}")
      end
      approved
    rescue Refused => e
      output.puts("--- nothing applied: #{e.message}")
      false
    end

    def self.ask(input, output)
      output.print("Apply these changes? [y/N] ")
      input.gets.to_s.strip.downcase.start_with?("y")
    end
  end
end
