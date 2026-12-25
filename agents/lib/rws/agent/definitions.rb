# frozen_string_literal: true

require "json"
require "open3"
require "rws/terminal"

module RWS
  module Agent
    # What a search in the shell leads to: the definitions of the names it looked for, where neither its output nor the
    # conversation so far shows them. Definitions are found by the way each language writes them at the start of a line,
    # and their ends by indentation: no parser per language, so code laid out in an unusual way is missed or cut short.
    module Definitions
      CHARS = 1_500
      MOST = 3 # definitions of one name: more say little about which one is meant
      MAX_BYTES = 1_000_000 # of one file
      WORDS = %w[if else elsif elif for foreach while until switch case catch return do try new throw await yield sizeof
                 match loop unless with when and or not in is].freeze
      MODIFIERS = "(?:(?:abstract|final|public|protected|private|internal|static|readonly|override|virtual|async|export|" \
                  "default|declare|sealed|open|data|suspend|inline|synchronized|native|partial|extern|unsafe|const|var|" \
                  "implicit|lazy|case)[ \\t]+)*"
      BLOCK = "class|interface|trait|enum|struct|namespace|module|object|record|protocol|extension|impl|union|mod|type"

      # Each has the groups `name`, and `kind` where the word before the name tells one.
      PATTERNS = {
        ruby: [/^[ \t]*(?:(?:private|protected|public|module_function|private_class_method)[ \t]+)?(?<kind>def)[ \t]+(?:[\w.]+\.)?(?<name>[a-zA-Z_]\w*[?!=]?|[^\s\w(]+)/,
               /^[ \t]*(?<kind>class|module)[ \t]+(?:\w+::)*(?<name>[A-Z]\w*)/, /^[ \t]*(?<name>[A-Z]\w*)[ \t]*=(?![=~>])/],
        python: [/^[ \t]*(?:async[ \t]+)?(?<kind>def|class)[ \t]+(?<name>\w+)/, /^(?<name>[A-Za-z_]\w*)[ \t]*(?::[^=\n]+)?=(?!=)/],
        php: [/^[ \t]*#{MODIFIERS}(?<kind>function)[ \t]+&?(?<name>\w+)/, /^[ \t]*#{MODIFIERS}(?<kind>class|interface|trait|enum)[ \t]+(?<name>\w+)/,
              /^[ \t]*#{MODIFIERS}const[ \t]+(?:\w+[ \t]+)?(?<name>\w+)[ \t]*=/,
              /^[ \t]*(?:(?:public|protected|private|static|readonly|var)[ \t]+)+(?:[?\w\\|]+[ \t]+)?(?<kind>\$)(?<name>\w+)/],
        rust: [/^[ \t]*(?:pub(?:\([^)]*\))?[ \t]+)?(?:(?:default|async|const|unsafe|extern(?:[ \t]+"[^"]*")?)[ \t]+)*(?<kind>fn|struct|enum|trait|union|type|mod|const|static)[ \t]+(?:mut[ \t]+)?(?<name>\w+)/,
               /^[ \t]*(?:unsafe[ \t]+)?(?<kind>impl)(?:<[^{]*?>)?[ \t]+(?:[^{;]*?\bfor[ \t]+)?(?:\w+::)*(?<name>\w+)/,
               /^[ \t]*(?<kind>macro_rules)![ \t]*(?<name>\w+)/],
        go: [/^(?<kind>func)[ \t]+(?:\([^)]*\)[ \t]*)?(?<name>\w+)/, /^(?<kind>type|const|var)[ \t]+(?<name>\w+)/,
             /^\t(?<name>[A-Z]\w*)[ \t]+(?:[\w.\[\]*]+[ \t]+)?=[ \t]/],
        c: [/^(?!\s|#|\/|\*|(?:typedef|return|else|case|using|namespace|extern "C")\b)[\w:<>*&~,\[\] \t]+?(?:[ \t*&]|\n)(?:\w+::)*(?<name>~?\w+)[ \t]*\((?:[^;{}()]|\([^;{}()]*\))*\)[\w \t\n]*\{/,
            /^[ \t]*#[ \t]*(?<kind>define)[ \t]+(?<name>\w+)/, /^[ \t]*(?:typedef[ \t]+)?(?<kind>struct|enum|union|class|namespace)[ \t]+(?:\w+[ \t]+)?(?<name>\w+)[^;(){}=]*\{/,
            /^typedef[ \t][^;{}]*?\b(?<name>\w+)[ \t]*;/, /^\}[ \t]*(?<name>\w+)[ \t]*;/,
            /^(?:static|const|extern)[ \t][\w \t*]*?\b(?<name>\w+)(?:\[[^\]]*\])*[ \t]*=/],
        js: [/^[ \t]*#{MODIFIERS}(?<kind>function)\*?[ \t]+(?<name>[\w$]+)/, /^[ \t]*#{MODIFIERS}(?<kind>class|interface|enum|namespace|type)[ \t]+(?<name>[\w$]+)/,
             /^(?:export[ \t]+)?(?:const|let|var)[ \t]+(?<name>[\w$]+)/, /^[ \t]+(?:const|let|var)[ \t]+(?<name>[\w$]+)[ \t]*=[ \t]*(?:async[ \t]*)?(?:function\b|\([^()]*\)[ \t]*=>|\w+[ \t]*=>)/,
             /^[ \t]+#{MODIFIERS}(?:(?:get|set)[ \t]+)?\*?(?<name>[\w$#]+)[ \t]*(?:<[^>()]*>)?\([^;]*?\)[ \t]*(?::[^={};]+)?\{/,
             /^(?:module\.)?exports\.(?<name>[\w$]+)[ \t]*=/],
        other: [/^[ \t]*(?:@\w+[ \t]+)*#{MODIFIERS}(?<kind>#{BLOCK}|fun|func|def|val)[ \t]+(?:\w+\.)?(?<name>\w+)/,
                /^[ \t]+#{MODIFIERS}(?:<[^>()]+>[ \t]+)?[\w<>\[\],.?]+[ \t]+(?<name>\w+)[ \t]*\([^;{}]*\)[\w \t,.\n]*\{/,
                /^[ \t]+#{MODIFIERS}(?<name>[A-Z]\w*)[ \t]*\([^;{}]*\)[\w \t,.\n]*\{/],
      }.freeze
      LANGUAGES = { ruby: %w[rb rake gemspec ru], python: %w[py pyi], php: %w[php], rust: %w[rs], go: %w[go],
                    c: %w[c h cc cpp cxx hh hpp hxx m mm y l inc], js: %w[js jsx mjs cjs ts tsx mts cts vue svelte],
                    other: %w[java kt kts cs swift scala groovy dart] }.flat_map { |lang, exts| exts.map { [_1, lang] } }.to_h.freeze
      VALUES = %w[$ const var static].freeze
      HOLDERS = /\A(?:#{BLOCK})\z/

      KEYWORDS = %w[abstract final public protected private internal static readonly const class interface trait enum struct
                  namespace module function func impl type union macro_rules define typedef extern include require import package
                  using self this super void null none true false string bool boolean array float double long char unsigned].freeze

      # One definition: lines are counted from 1.
      Definition = Struct.new(:name, :kind, :path, :line, :last, :owner)

      module_function

      # The text to add after a search, or nil. shown: what the model has seen, as text in which it may be JSON-escaped.
      def after(command, project, shown)
        room = CHARS
        parts = find(names(command).first(8), project).flat_map do |_, found|
          next [] if found.size > MOST

          found.reject { |d| declared?(d, project) || shown?(d, project, shown) }
        end
        texts = parts.uniq { [_1.path, _1.line] }.filter_map do |d|
          text = code(d, project, [room, CHARS / 2].min)
          text = "#{head(d)}: #{lines(d, project).first.to_s.strip[0, 160]}" if text.size > room
          next if text.size > room

          room -= text.size + 1
          text
        end
        "Defined in this project (added by rws):\n#{texts.join("\n")}\n" unless texts.empty?
      end

      # The names that the greps of a shell command look for.
      GREP = /(?<![\w.\/-])(?:grep|egrep|rg|ag)(?<options>(?:[ \t]+-[\w-]+(?:=(?:"[^"]*"|'[^']*'|[^\s"']+))?(?:[ \t]+\d+(?=[ \t]))?)*)[ \t]+(?<pattern>"(?:[^"\\]|\\.)*"|'[^']*'|[^\s;|&<>"']+)/m
      def names(command)
        command = command.sub(/<<-?~?\s*['"]?(\w+)['"]?.*?^\s*\1\b/m, "")
        found = []
        command.scan(GREP) do
          m = Regexp.last_match
          next if m[:options].match?(/[ \t]-[a-zA-Z]*[vf]|--(?:invert|files?)/)

          found.concat(m[:pattern].gsub(/\\[bwsdWSD<>]/, " ").scan(/(?<![\w$])[A-Za-z_]\w{3,}(?!\w)/))
        end
        found.uniq - WORDS - KEYWORDS
      end

      # { name => its definitions } in the files git knows or would add, tests left out, without names that many share.
      def find(names, project)
        return {} if names.empty?

        out, status = Open3.capture2("git", "-c", "core.fsmonitor=false", "-C", project, "grep", "-I", "-n", "-w", "-F", "-z", "--untracked",
                                     "--no-color", "--full-name", *names.flat_map { ["-e", _1] }, err: File::NULL)
        return {} unless status.success?

        paths = names.to_h { [_1, {}] }
        shared = Hash.new(0)
        head = /(?<!['"$>\w])(?:#{names.join('|')})(?!['"\w])/ # most lines only use a name, and are dropped at once
        out.b.each_line do |text|
          path, _, line = text.split("\0", 3)
          next unless line&.match?(head) && (lang = language(path)) && !test?(path)

          heads = PATTERNS.fetch(lang).filter_map { |pattern| line.match(pattern) }
                          .reject { |m| VALUES.include?(m.named_captures["kind"]) }.map { _1[:name] }
          names.each do |name|
            # What only a head over several lines tells is asked of the whole file.
            certain = heads.include?(name)
            shared[name] += 1 if certain
            paths[name][path] = true if certain ||
                                        (%i[c js other].include?(lang) && line.include?(name) && line.match?(/\A[^='"]*\b#{name}[ \t]*\(/))
          end
        end
        scans = Hash.new { |all, path| all[path] = scan(path, read(path, project), language(path)) }
        paths.reject { |name, _| shared[name] > MOST }.to_h do |name, list|
          [name, list.keys.first(20).flat_map { |path| scans[path].select { _1.name == name && !VALUES.include?(_1.kind) } }]
        end
      end

      # A function an interface only names: a search shows as much.
      def declared?(d, project) = %w[function fn].include?(d.kind) && lines(d, project).last.to_s.match?(/;\s*\z/)

      # Whether the model has seen the code: most of its lines, as they are or escaped in JSON.
      def shown?(d, project, shown)
        lines = lines(d, project).map(&:strip).select { _1.size > 3 }.first(40)
        seen = lines.count { |l| shown.include?(l) || shown.include?(JSON.generate(l)[1..-2]) }
        seen * 2 > lines.size
      end

      def read(path, project)
        full = File.join(project, path)
        return "" unless File.lstat(full).file? && File.size(full) <= MAX_BYTES

        text = File.binread(full)
        text.force_encoding(Encoding::UTF_8).valid_encoding? ? text : text.scrub
      rescue SystemCallError
        ""
      end

      def language(path) = LANGUAGES[File.extname(path).delete_prefix(".").downcase]

      def test?(path) = path.match?(%r{(?:\A|/)(?:tests?|specs?|__tests__|features|fixtures|examples?)/|[._-](?:test|spec)s?\.\w+\z|(?:\A|/)test_[^/]*\z}i)

      def scan(path, text, lang)
        lines = text.lines
        starts = [0]
        lines.each { starts << starts.last + _1.bytesize } # in bytes: counting characters is slow where not all are ASCII
        found = {}
        PATTERNS.fetch(lang).each do |pattern|
          kinds = pattern.names.include?("kind")
          text.scan(pattern) do
            m = Regexp.last_match
            next if WORDS.include?(m[:name])

            first = starts.bsearch_index { _1 > m.byteoffset(0).first } || starts.size
            named = starts.bsearch_index { _1 > m.byteoffset(0).last - 1 } || starts.size
            found[[first, m[:name]]] ||= [m, kinds ? m[:kind] : nil, named]
          end
        end
        open = []
        found.sort_by { |(first, _), _| first }.map do |(first, name), (_, kind, named)|
          indent = width(lines[first - 1])
          last = kind == "define" ? continued(lines, first) : finish(lines, first, named, indent, lang)
          open.pop while open.last && open.last.last < first
          d = Definition.new(name.dup, kind, path, first, last, open.reverse.find { _1.kind&.match?(HOLDERS) && _1.last >= last })
          open << d
          d
        end
      end

      def width(line) = line[/\A[ \t]*/].size

      def continued(lines, at)
        at += 1 while lines[at - 1]&.match?(/\\\r?\n\z/)
        [at, lines.size].min
      end

      # The last line of what starts at line `first` with this indent: the line that closes it, or the one before the
      # next line that is not further in.
      def finish(lines, first, named, indent, lang)
        last = named
        (named + 1..lines.size).each do |n|
          line = lines[n - 1]
          next if line.strip.empty?

          if width(line) > indent
            last = n
            next
          end
          next if lang == :c && line.match?(/\A(?:#|\w+:\s*(?:\/[\/*].*)?$)/)
          return last if width(line) < indent && lang != :c

          case line.lstrip
          when /\A(?:\{|where\b)/ then last = n
          when /\A[)\]](?!.*[;}]\s*$)/ then last = n
          when /\A(?:[})\]]|end\b)/ then return n
          else return last
          end
        end
        last
      end

      def lines(d, project) = read(d.path, project).lines(chomp: true)[(d.line - 1)..(d.last - 1)].to_a

      def head(d) = "#{d.path}:#{d.line}#{"-#{d.last}" if d.last > d.line}#{" in #{[d.owner.kind, d.owner.name].compact.join(' ')}" if d.owner}"

      # The code as it stands in the file; of one that is too long, the start.
      def code(d, project, room)
        lines = lines(d, project)
        kept = lines.each_with_object([]) { |l, all| all.sum { _1.size + 1 } + l.size > room ? (break all) : all << l }
        kept = [lines.first.to_s[0, room]] if kept.empty?
        rest = "... to line #{d.last}" if kept.size < lines.size
        [head(d), *kept, *rest].map { Terminal.sanitize(_1) }.join("\n")
      end
    end
  end
end
