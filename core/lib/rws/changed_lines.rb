# frozen_string_literal: true

module RWS
  # What a turn's writes did to the lines of text files: like changes are one group, so that a change made in 300 files
  # is read once, and the places where it came out differently stand out.
  module ChangedLines
    # path and line of one place (the line in the new text), and its lines before and after.
    Place = Data.define(:path, :line, :removed, :added)
    # The places with the same change. Of a change of one line, from and to are the part that differs; else to is nil.
    Group = Data.define(:from, :to, :places) do
      def files = places.map(&:path).uniq.size
    end

    MAX_LINES = 50_000 # of one file; a longer one is only counted
    MAX_BYTES = 32 * 1024 * 1024 # of all files of a turn
    MAX_TABLE = 250_000 # cells of the table that compares two stretches with no unique line in common

    module_function

    # files: [path, before, after] with the bytes of both. Groups, the most frequent first, then in the order written.
    def groups(files)
      budget = MAX_BYTES
      places = files.flat_map do |path, before, after|
        budget -= before.bytesize + after.bytesize
        next [] if budget.negative?

        a, b = [before, after].map { lines(_1) }
        a && b ? hunks(a, b).flat_map { |at, removed, added| split(path, at, removed, added) } : []
      end
      places.group_by { key(_1) }.map { |(from, to), list| Group.new(from: from, to: to, places: list) }
            .sort_by.with_index { |g, i| [-g.places.size, i] }
    end

    # nil for what is not text.
    def lines(bytes)
      text = bytes.dup.force_encoding(Encoding::UTF_8)
      return nil if !text.valid_encoding? || text.include?("\0") || text.count("\n") > MAX_LINES

      text.lines.map(&:chomp)
    end

    # A stretch with as many lines before as after is that many places, one line each.
    def split(path, at, removed, added)
      return [Place.new(path: path, line: at + 1, removed: removed, added: added)] unless removed.size == added.size

      removed.zip(added).each_with_index.filter_map do |(r, a), i|
        Place.new(path: path, line: at + i + 1, removed: [r], added: [a]) unless r == a
      end
    end

    def key(place)
      return [[place.removed, place.added], nil] unless place.removed.size == 1 && place.added.size == 1

      core(place.removed[0], place.added[0])
    end

    # The words and signs by which two lines differ, without what they share at both ends.
    def core(before, after)
      a, b = [before, after].map { _1.scan(/\w+|\s+|[^\w\s]/) }
      head = 0
      head += 1 while head < a.size && head < b.size && a[head] == b[head]
      tail = 0
      tail += 1 while tail < a.size - head && tail < b.size - head && a[-1 - tail] == b[-1 - tail]
      [a, b].map { _1[head...(_1.size - tail)].join }
    end

    # [index in b, lines of a, lines of b] of each stretch where a and b differ.
    def hunks(a, b)
      out = []
      stack = [[0, a.size, 0, b.size]]
      until stack.empty?
        al, ah, bl, bh = stack.pop
        while al < ah && bl < bh && a[al] == b[bl]
          al += 1
          bl += 1
        end
        while al < ah && bl < bh && a[ah - 1] == b[bh - 1]
          ah -= 1
          bh -= 1
        end
        next if al == ah && bl == bh

        common = al < ah && bl < bh ? anchors(a, al, ah, b, bl, bh) : []
        if common.empty?
          out << [bl, a[al...ah], b[bl...bh]]
          next
        end
        # The stretches between the lines in common, the first on top of the stack.
        parts = []
        common.each do |i, j|
          parts << [al, i, bl, j]
          al = i + 1
          bl = j + 1
        end
        stack.concat([*parts, [al, ah, bl, bh]].reverse)
      end
      out
    end

    # Pairs of indexes of equal lines, rising in both: of lines that are unique on both sides, else of a longest common
    # subsequence when the stretch is small enough for its table.
    def anchors(a, al, ah, b, bl, bh)
      once = ->(list, from, to) { (from...to).group_by { list[_1] }.select { |_, at| at.size == 1 } }
      right = once.(b, bl, bh)
      pairs = once.(a, al, ah).filter_map { |line, (i)| [i, right[line][0]] if right[line] }.sort
      return rising(pairs) unless pairs.empty?
      return [] if (ah - al) * (bh - bl) > MAX_TABLE

      table = Array.new(ah - al + 1) { Array.new(bh - bl + 1, 0) }
      (ah - al - 1).downto(0) do |i|
        (bh - bl - 1).downto(0) do |j|
          table[i][j] = a[al + i] == b[bl + j] ? table[i + 1][j + 1] + 1 : [table[i + 1][j], table[i][j + 1]].max
        end
      end
      found = []
      i = j = 0
      while i < ah - al && j < bh - bl
        if a[al + i] == b[bl + j]
          found << [al + i, bl + j]
          i += 1
          j += 1
        elsif table[i + 1][j] >= table[i][j + 1] then i += 1
        else j += 1
        end
      end
      found
    end

    # The longest run of pairs (sorted by the first) whose second rises too.
    def rising(pairs)
      tops = [] # tops[n]: index of the pair with the smallest second that ends a run of n + 1
      before = []
      pairs.each_with_index do |(_, j), k|
        n = tops.bsearch_index { pairs[_1][1] >= j } || tops.size
        before[k] = n.zero? ? nil : tops[n - 1]
        tops[n] = k
      end
      run = []
      k = tops.last
      while k
        run << pairs[k]
        k = before[k]
      end
      run.reverse
    end
  end
end
