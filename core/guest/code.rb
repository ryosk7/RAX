# frozen_string_literal: true

# Code: the project's Ruby as Prism sees it, for the LLM's turns (loaded into the guest at boot, before the driver's
# boot, so it is part of every session and not of its image). Each query parses only the files that changed since the
# last one and returns Hits: one line per hit, after a line that says how many files were read, so one call is the
# whole answer.
#
#   Code.defs(:fetch_user)          definitions (def, class, module) named so, or matching a Regexp
#   Code.calls(:fetch_user)         call sites of a method
#   Code.consts(:Settings)          references to a constant
#   Code.comments(/TODO|FIXME/)     comments matching
#   Code.rename(:fetch_user, :find_user)
#                                   renames a method: its definitions and its call sites, nothing else
#
# Every method takes under: (a directory or file, default the project) and returns Hits.
module Code
  Hit = Data.define(:path, :line, :kind, :name, :text) do
    def to_s = "#{path}:#{line} #{text}"
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  # The hits of one query, and how many files it read. Not an Array, so `puts hits` prints the summary line too.
  class Hits
    include Enumerable
    attr_reader :files

    def initialize(hits, files)
      @hits = hits.freeze
      @files = files
    end

    def each(&) = @hits.each(&)
    def size = @hits.size
    def [](i) = @hits[i]
    def empty? = @hits.empty?
    def to_a = @hits.dup

    def summary = "#{size} #{size == 1 ? 'hit' : 'hits'} in #{map(&:path).uniq.size} of #{files} .rb files read"
    def to_s = ([summary] + map(&:to_s)).join("\n")
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  # Per file: [mtime, size, summary], where summary holds plain data only.
  @cache = {}

  class << self
    def defs(name = nil, under: ".") = query(under) { |s| s[:defs] }.then { |h| filter(h, name) }
    def calls(name, under: ".") = filter(query(under) { |s| s[:calls] }, name)
    def consts(name, under: ".") = filter(query(under) { |s| s[:consts] }, name)
    def comments(pattern, under: ".") = Hits.new(query(under) { |s| s[:comments] }.select { _1.text.match?(pattern) }, @last_files)

    # Renames a method: each def of it and each call of it, by Prism's locations, so a longer name that starts the
    # same (fetch_user_count) or a string is never touched. Returns the hits it changed.
    def rename(from, to, under: ".")
      from = from.to_s
      changed = []
      paths(under).each do |path|
        source = File.read(full(path))
        result = Ruby::Prism.parse(source)
        spots = []
        walk(result.value) do |node|
          case node
          when Ruby::Prism::DefNode then spots << node.name_loc if node.name.to_s == from
          when Ruby::Prism::CallNode then spots << node.message_loc if node.name.to_s == from && node.message_loc
          end
        end
        next if spots.empty?

        bytes = source.b
        spots.sort_by(&:start_offset).reverse_each { bytes[_1.start_offset, _1.length] = to.to_s.b }
        File.write(full(path), bytes.force_encoding(source.encoding))
        spots.each { changed << Hit.new(path:, line: _1.start_line, kind: :rename, name: to.to_sym, text: "#{from} -> #{to}") }
      end
      Hits.new(changed.sort_by { [_1.path, _1.line] }, @last_files)
    end

    private

    def filter(hits, name)
      list = name.nil? ? hits : hits.select { name.is_a?(Regexp) ? _1.name.to_s.match?(name) : _1.name.to_s == name.to_s }
      Hits.new(list, @last_files)
    end

    # The project's .rb files under a directory (or the one file), as paths relative to the project.
    def paths(under)
      base = File.expand_path(under.to_s, PROJECT.to_s)
      root = "#{PROJECT}/"
      list = File.file?(base) ? [base] : Dir.glob("**/*.rb", base:).map { File.join(base, _1) }
      list = list.map { _1.delete_prefix(root) }.reject { _1.start_with?(".git/") }.sort
      @last_files = list.size
      list
    end

    def full(path) = File.join(PROJECT.to_s, path)

    def query(under)
      hits = []
      paths(under).each do |path|
        st = File.stat(full(path))
        entry = @cache[path]
        entry = @cache[path] = [st.mtime, st.size, summarize(path)] unless entry && entry[0] == st.mtime && entry[1] == st.size
        hits.concat(yield(entry[2]))
      end
      hits
    end

    def summarize(path)
      source = File.read(full(path))
      result = Ruby::Prism.parse(source)
      lines = source.lines
      hit = ->(kind, name, line) { Hit.new(path:, line:, kind:, name:, text: lines[line - 1].to_s.strip[0, 160]) }
      s = { defs: [], calls: [], consts: [], comments: [] }
      walk(result.value) do |node|
        case node
        when Ruby::Prism::DefNode then s[:defs] << hit.(:def, node.name, node.location.start_line)
        when Ruby::Prism::ClassNode, Ruby::Prism::ModuleNode
          s[:defs] << hit.(node.is_a?(Ruby::Prism::ClassNode) ? :class : :module, node.constant_path.slice.to_sym, node.location.start_line)
        when Ruby::Prism::CallNode then s[:calls] << hit.(:call, node.name, node.location.start_line)
        when Ruby::Prism::ConstantReadNode then s[:consts] << hit.(:const, node.name, node.location.start_line)
        when Ruby::Prism::ConstantPathNode then s[:consts] << hit.(:const, node.slice.to_sym, node.location.start_line)
        end
      end
      result.comments.each do |c|
        s[:comments] << Hit.new(path:, line: c.location.start_line, kind: :comment, name: :comment, text: c.slice.strip[0, 160])
      end
      s
    end

    def walk(node, &block)
      stack = [node]
      while (n = stack.pop)
        block.call(n)
        stack.concat(n.compact_child_nodes.reverse)
      end
    end
  end
end
