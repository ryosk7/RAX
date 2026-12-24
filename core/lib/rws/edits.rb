# frozen_string_literal: true

require "fileutils"

module RWS
  # The writes of the box to the project (rax-next 3). The box journals each project path before its first write in a
  # turn: a line of <dir>/index, "N<TAB>kind<TAB>mode<TAB>path", and for a file or a link a blob <dir>/N with its
  # content or target (CRuby's box.c). This reads those entries, says what a turn changed, and puts the paths back.
  # Nothing here trusts the entries: a path that is absolute, has a "..", or lies under a link is refused.
  module Edits
    Entry = Data.define(:seq, :kind, :mode, :path)

    module_function

    # The entries of dir/index from line `from` (0-based) on, and the number of lines read.
    def read(dir, from = 0)
      index = File.join(dir, "index")
      return [[], from] unless File.file?(index)

      lines = File.binread(index).lines
      entries = lines.drop(from).filter_map do |line|
        seq, kind, mode, path = line.chomp.split("\t", 4)
        next unless seq&.match?(/\A\d+\z/) && %w[file link dir other absent].include?(kind) && path

        Entry.new(seq: seq.to_i, kind: kind, mode: mode.to_i(8), path: unescape(path))
      end
      [entries, lines.size]
    end

    def unescape(path) = path.gsub(/%([0-9A-F]{2})/) { _1[1..].hex.chr }.force_encoding(Encoding::UTF_8)

    # One line per path, in the order first written: what the turn did to it.
    def summary(project, dir, entries)
      entries.uniq(&:path).filter_map do |e|
        target = File.join(project, e.path)
        now = lstat(target)
        before = e.kind == "file" ? File.binread(File.join(dir, e.seq.to_s)) : nil
        case
        when e.kind == "absent" && now.nil? then nil
        when now.nil? then "#{e.path} (deleted#{before ? ", -#{count_lines(before)}" : ''})"
        when now.directory? then e.kind == "dir" ? nil : "#{e.path}/ (new directory)"
        when !now.file? then "#{e.path} (#{now.ftype})"
        when before.nil? then "#{e.path} (new, +#{count_lines(File.binread(target))})"
        else
          after = File.binread(target)
          next nil if after == before && (now.mode & 0o7777) == e.mode

          added, removed = diff_counts(before, after)
          "#{e.path} (+#{added} -#{removed})"
        end
      end
    end

    def lstat(path)
      File.lstat(path)
    rescue SystemCallError
      nil
    end

    def count_lines(bytes) = bytes.empty? ? 0 : bytes.count("\n") + (bytes.end_with?("\n") ? 0 : 1)

    # Lines added and removed, counted as multisets of lines: a moved line counts as neither.
    def diff_counts(before, after)
      a = before.lines.tally
      b = after.lines.tally
      added = b.sum { |line, n| [n - a.fetch(line, 0), 0].max }
      removed = a.sum { |line, n| [n - b.fetch(line, 0), 0].max }
      [added, removed]
    end

    # Puts each path back as the entries found it, newest entry first. Returns the paths restored and the problems.
    def undo(project, dir, entries)
      restored = []
      problems = []
      entries.reverse_each do |e|
        target = safe_target(project, e.path)
        restore(target, dir, e)
        restored << e.path
      rescue SystemCallError, ArgumentError => error
        problems << "#{e.path}: #{error.message}"
      end
      [restored.uniq.reverse, problems]
    end

    def restore(target, dir, e)
      current = lstat(target)
      case e.kind
      when "absent"
        return if current.nil?

        current.directory? ? Dir.rmdir(target) : File.delete(target)
      when "dir"
        return if current&.directory?

        File.delete(target) if current
        Dir.mkdir(target, e.mode)
      when "file"
        FileUtils.rm_rf(target) if current&.directory?
        tmp = "#{target}.rws-undo-#{Process.pid}"
        File.binwrite(tmp, File.binread(File.join(dir, e.seq.to_s)))
        File.chmod(e.mode, tmp)
        File.rename(tmp, target)
      when "link"
        File.delete(target) if current && !current.directory?
        File.symlink(File.binread(File.join(dir, e.seq.to_s)), target)
      end
    end

    # The path in the project, refused when it could leave it: an absolute path, a "..", or a parent that is a link.
    def safe_target(project, rel)
      parts = rel.split("/")
      raise ArgumentError, "not a project path" if rel.start_with?("/") || parts.empty? || parts.any? { _1 == ".." || _1.empty? }

      parent = project
      parts[0..-2].each do |part|
        next if part == "."

        parent = File.join(parent, part)
        st = lstat(parent)
        raise ArgumentError, "#{parent} is not a directory" if st && !st.directory?
      end
      File.join(project, rel)
    end
  end
end
