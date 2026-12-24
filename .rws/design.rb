# frozen_string_literal: true

# Design: the facts of rws's design that the code can be checked against, kept as Ruby (D-0034). Each fact says what a
# part is for, which the code alone does not say; Design.check compares the facts with the code and prints each
# difference. Run it after a change, as Decisions.check.
#
#   Design.frames, .records, .commands, .env    print one line each; Design.frame("run").fields is a Hash of meanings
#   Design.check                                 facts against code, the paths the current docs name, the design
#                                                sections the code cites, the Ruby version and CRuby branch the
#                                                docs name as current, and the decisions their tables list
#
# docs/design/rws-design.md is the design's prose; where a table there would repeat a fact kept here, it points here.
module Design
  # A JSON frame between the host and the driver in the box (design 6.2). `from` is :host or :box.
  Frame = Data.define(:name, :from, :fields, :about) do
    def to_s = "#{name} (#{from == :host ? 'host -> box' : 'box -> host'}): #{fields.keys.join(', ')}"
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  # A record type of journal.jsonl (design 8.2). Every record also has v, n, t, at and sum.
  Record = Data.define(:type, :fields, :about) do
    def to_s = "#{type}: #{fields.keys.join(', ')}"
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  # A command of `rws`: layer 2 (core/lib/rws/cli.rb) or layer 3 (added by agents/lib/rws/extension.rb).
  Command = Data.define(:name, :layer, :about) do
    def to_s = "rws #{name} (layer #{layer}): #{about}"
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  # An environment variable rws reads.
  Env = Data.define(:name, :about) do
    def to_s = "#{name}: #{about}"
    alias_method :inspect, :to_s
    def pretty_print(q) = q.text(to_s)
  end

  FRAMES = [
    Frame.new("boot", :box, { "ruby" => "RUBY_VERSION", "platform" => "RUBY_PLATFORM",
                              "boot_ms" => "the driver's boot time", "locals" => "always empty at boot" },
              "the driver's reply to RWS::Driver.boot, after it captured its methods and marked the baseline"),
    Frame.new("run", :host, { "turn" => "the turn's number", "code" => "the LLM's code",
                              "soft_ms" => "the soft clock: the turn raises RWS::TurnTimeout after it",
                              "value_chars" => "the most characters of the value's inspect",
                              "snapshot_ms" => "the time the image's dump may take",
                              "snapshot_bytes" => "the largest image kept" },
              "one turn"),
    Frame.new("result", :box, { "turn" => "the turn's number", "status" => "ok, error or timeout",
                                "value" => "the value, inspected and cut", "error" => "class, message and frames",
                                "changes" => "defined, assigned, changed and removed (design 7.2)",
                                "warnings" => "the turn's Warning.warn calls",
                                "losses" => "what the image could not keep", "snapshot" => "the image, base64",
                                "ms" => "time spent running Ruby and dumping the image",
                                "allocated" => "objects the turn allocated",
                                "locals" => "the session's local variables", "inventory" => "the session's names",
                                "kept" => "the session's notes (keep)" },
              "the turn's outcome; the host journals it and makes a RWS::Result of it"),
    Frame.new("load", :host, { "files" => "the .rws/*.rb files, in name order", "soft_ms" => "the soft clock" },
              "the project's knowledge, loaded at every session start"),
    Frame.new("loaded", :box, { "loaded" => "the files that loaded", "errors" => "the files that raised, and why",
                                "ms" => "the time it took" },
              "the reply to load"),
    Frame.new("restore", :host, { "snapshot" => "the latest image, base64, or nil", "kept" => "the session's notes" },
              "a new box takes over the session"),
    Frame.new("restored", :box, { "failed" => "what the image could not bring back, with the error",
                                  "ms" => "the time it took", "locals" => "the session's local variables",
                                  "inventory" => "the session's names" },
              "the reply to restore"),
    Frame.new("unknown", :box, { "request" => "the request's t" }, "the reply to a request the driver does not know"),
  ].freeze

  RECORDS = [
    Record.new("session_open", { "project" => "the project's real path", "ruby" => "the box Ruby's version",
                                 "platform" => "RUBY_PLATFORM", "rws_version" => "RWS::VERSION" },
               "the session began, or began again after a reset"),
    Record.new("guest_start", { "reason" => "new, restore or kill", "boot_ms" => "the driver's boot time",
                                "restore_ms" => "the restore's time", "failed" => "what the image could not bring back" },
               "a box was made for the session"),
    Record.new("knowledge_load", { "loaded" => "the .rws files that loaded", "errors" => "the ones that raised" },
               "the project's knowledge was loaded into the box"),
    Record.new("turn_begin", { "turn" => "the turn's number", "code_ref" => "the code's blob" },
               "written before the code runs"),
    Record.new("turn_edits", { "turn" => "the turn's number", "dir" => "edits/<box>, the box's edit journal",
                               "from" => "the first line of that journal's index the turn wrote",
                               "to" => "the line after its last" },
               "the turn wrote project files; undo reads these lines"),
    Record.new("turn_end", { "turn" => "the turn's number", "status" => "ok, error or timeout",
                             "value_ref" => "the value's blob", "output_ref" => "the output's blob",
                             "error_ref" => "the error's blob, or nil", "changes_ref" => "the changes' blob",
                             "code_ref" => "the code's blob", "snapshot" => "the turn whose image is stored, or nil",
                             "locals" => "the session's locals", "losses" => "what the image could not keep",
                             "kept" => "the session's notes", "ms" => "the turn's times",
                             "allocated" => "objects the turn allocated" },
               "the turn finished"),
    Record.new("turn_killed", { "turn" => "the turn's number", "limit" => "the budget or clock that ended it",
                                "output_ref" => "the output until then" },
               "a budget or the hard clock ended the turn and the box was stopped"),
    Record.new("turn_undone", { "turn" => "the turn put back", "restored" => "the paths put back",
                                "problems" => "the paths that could not be" },
               "rws undo"),
    Record.new("session_reset", { "archive" => "where the old session went" }, "rws reset"),
    Record.new("tail_truncated", { "at_n" => "the record number where the cut was", "bytes" => "the bytes cut" },
               "a torn last line was cut when the journal was opened"),
  ].freeze

  COMMANDS = [
    Command.new("ruby", 2, "run code (-e or stdin) in the project's session"),
    Command.new("undo", 2, "put back the latest turn's writes"),
    Command.new("reset", 2, "archive the session and start empty"),
    Command.new("stop", 2, "stop the project's host; the next call starts one"),
    Command.new("doctor", 2, "check the requirements and run a contained test turn"),
    Command.new("host", 2, "the project's host; the entries start it"),
    Command.new("version", 2, "print the version (also --version)"),
    Command.new("setup", 3, "install rws for Codex or Claude Code (D-0027, D-0028 for --handoff)"),
    Command.new("hook", 3, "the agents' hooks: session-start, user-prompt-submit"),
  ].freeze

  ENV_VARS = [
    Env.new("RWS_HOME", "the store (default $XDG_DATA_HOME/rws or ~/.local/share/rws)"),
    Env.new("RWS_RUBY", "the box Ruby bin/rws runs (default ~/dev/cruby/install/bin/ruby)"),
    Env.new("RWS_HOST_IDLE_S", "seconds without a request before the host exits (default 1800)"),
    Env.new("RWS_HANDOFF_LIMIT", "the context size in tokens at which the --handoff hook asks for a subagent"),
Env.new("RWS_BOX_RUBY", "the box Ruby box/escape_test.rb runs the escapes in"),
Env.new("RWS_BOX_STOP_AFTER", "the escape suite: box/harness.rb stops the box after these seconds"),
Env.new("RWS_BOX_MEASURE_IDLE", "the escape suite: box/harness.rb reports what is still running after a run"),
Env.new("RWS_PROBE", "the escape suite: a value the host sets, to see whether a box reads the host's ENV"),
Env.new("RWS_OWN", "the escape suite: a value a box sets, to see whether its ENV is its own"),
  ].freeze

  # The docs that state the current design; Design.check checks the paths they name.
  CURRENT_DOCS = %w[README.md AGENTS.md CLAUDE.md box/README.md docs/design/rws-design.md
                    docs/design/ruby-feature.md].freeze
  # Names in the current docs that look like paths of this repository and are not, with what they are.
  NOT_PATHS = { "test/ruby/test_box.rb" => "CRuby's test of Ruby::Box, in the rws-master branch",
                "box/image" => "the feature Ruby::Box::Image is required by" }.freeze
  # Paths a current doc may name as removed, where the line or the one before says so (REMOVED_WORDS); they must not
  # come back.
  REMOVED = %w[core/lib/rax/http_transport.rb core/lib/rax/sse.rb core/lib/rws/http_transport.rb core/lib/rws/sse.rb
               test/fixtures/openai_compatible core/lib/rws/mcp.rb].freeze
  REMOVED_WORDS = /\b(?:remove|removed|removal|went|gone|deleted|no longer)\b/i
  # Files at the top of the repository a doc may name; the paths check reads these names in backticks.
  TOP_FILES = %w[Makefile Rakefile Gemfile .ruby-version].freeze

  # What the repository runs on now: the Ruby of .ruby-version and the CRuby branch box/build-ruby builds. A current
  # doc that names another Ruby version (after Ruby, CRuby, v or pinned to) or an earlier branch does so only on a
  # line that places it in the past.
  BRANCHES = /\brax-(?:box|master)\b/
  PAST_WORDS = /\b(?:was|were|made|replaces|replaced|before|history|earlier|stock|measured|on rax-box)\b|\(Ruby \d/
  # Where the code says what it does: frames, records, commands and the design sections it cites are read here.
  CODE_GLOB = "{bin/*,core/**/*.rb,agents/**/*.rb,box/*.rb,box/build-ruby}"

  class << self
    def frames = puts(FRAMES) || nil
    def records = puts(RECORDS) || nil
    def commands = puts(COMMANDS) || nil
    def env = puts(ENV_VARS) || nil
    def frame(name) = FRAMES.find { _1.name == name } || raise(KeyError, "no frame #{name}")
    def record(type) = RECORDS.find { _1.type == type } || raise(KeyError, "no record #{type}")

    # Prints what it compared and each difference between the facts above and the project at root.
    def check(root = Dir.pwd)
      found = { "frames" => Check.frames(root), "records" => Check.records(root), "commands" => Check.commands(root),
                "env" => Check.env(root), "paths" => Check.paths(root), "sections" => Check.sections(root),
                "state" => Check.state(root), "decisions" => Check.decisions(root) }
      all = found.flat_map { |what, list| list.map { "#{what}: #{_1}" } }
      puts "checked #{found.keys.join(', ')}: #{all.empty? ? 'no differences' : "#{all.size} differences"}"
      puts all
      nil
    end
  end

  # What the code says, read with Prism, and how it differs from the facts.
  module Check
    module_function

    def files(root, glob = CODE_GLOB)
      Dir.glob(glob, base: root).select { File.file?(File.join(root, _1)) }.sort
    end

    def ruby_files(root) = files(root).select { _1.end_with?(".rb") }

    def each_node(node, &)
      yield node
      node.compact_child_nodes.each { each_node(_1, &) }
    end

    def parse(root, rel) = Ruby::Prism.parse_file(File.join(root, rel)).value

    def string(node) = node.is_a?(Ruby::Prism::StringNode) ? node.unescaped : nil

    # Each hash literal with a "t" key whose value is a string: the frames the code writes, by name and side.
    def code_frames(root)
      out = Hash.new { |h, k| h[k] = { from: nil, fields: [] } }
      ruby_files(root).each do |rel|
        from = rel.start_with?("core/guest/") ? :box : :host
        each_node(parse(root, rel)) do |node|
          next unless node.is_a?(Ruby::Prism::HashNode) || node.is_a?(Ruby::Prism::KeywordHashNode)

          pairs = node.elements.grep(Ruby::Prism::AssocNode).to_h { [string(_1.key), _1.value] }
          name = pairs["t"] && string(pairs["t"])
          next unless name

          out[name][:from] ||= from
          out[name][:fields] |= pairs.keys.compact - ["t"]
        end
      end
      out
    end

    def frames(root)
      code = code_frames(root)
      diffs = FRAMES.flat_map do |f|
        next ["#{f.name}: no such frame in the code"] unless code.key?(f.name)

        c = code[f.name]
        list = []
        list << "#{f.name}: the code sends it from the #{c[:from]}" if c[:from] != f.from
        list += (c[:fields] - f.fields.keys).map { "#{f.name}: field #{_1} is not in the facts" }
        list + (f.fields.keys - c[:fields]).map { "#{f.name}: field #{_1} is not in the code" }
      end
      diffs + (code.keys - FRAMES.map(&:name)).map { "#{_1}: a frame in the code, not in the facts" }
    end

    JOURNAL_CALLS = %i[journal append append_durable].freeze

    # Each call of journal, append or append_durable with a symbol first: the records the code writes. A record given
    # as **hash takes the keys of the hash literal last assigned to that local in the same method.
    def code_records(root)
      out = Hash.new { |h, k| h[k] = [] }
      ruby_files(root).each do |rel|
        each_node(parse(root, rel)) do |defn|
          next unless defn.is_a?(Ruby::Prism::DefNode)

          hashes = {}
          each_node(defn) do |node|
            if node.is_a?(Ruby::Prism::LocalVariableWriteNode) && node.value.is_a?(Ruby::Prism::HashNode)
              hashes[node.name] = node.value.elements.grep(Ruby::Prism::AssocNode).filter_map { string(_1.key) }
            end
            next unless node.is_a?(Ruby::Prism::CallNode) && JOURNAL_CALLS.include?(node.name)

            args = node.arguments&.arguments || []
            next unless args.first.is_a?(Ruby::Prism::SymbolNode)

            keys = args.grep(Ruby::Prism::KeywordHashNode).flat_map do |kw|
              kw.elements.flat_map do |el|
                case el
                when Ruby::Prism::AssocNode then [el.key.respond_to?(:unescaped) ? el.key.unescaped : el.key.slice]
                when Ruby::Prism::AssocSplatNode
                  local = el.value
                  local = local.receiver while local.is_a?(Ruby::Prism::CallNode) && local.receiver
                  local.is_a?(Ruby::Prism::LocalVariableReadNode) ? hashes.fetch(local.name, []) : []
                else []
                end
              end
            end
            out[args.first.unescaped] |= keys
          end
        end
      end
      out
    end

    def records(root)
      code = code_records(root)
      diffs = RECORDS.flat_map do |r|
        next ["#{r.type}: no such record in the code"] unless code.key?(r.type)

        (code[r.type] - r.fields.keys).map { "#{r.type}: field #{_1} is not in the facts" } +
          (r.fields.keys - code[r.type]).map { "#{r.type}: field #{_1} is not in the code" }
      end
      diffs + (code.keys - RECORDS.map(&:type)).map { "#{_1}: a record in the code, not in the facts" }
    end

    # Layer 2's commands are CLI::COMMANDS in core/lib/rws/cli.rb; layer 3's are its CLI.add_command calls.
    def code_commands(root)
      out = {}
      cli = "core/lib/rws/cli.rb"
      if File.file?(File.join(root, cli))
        each_node(parse(root, cli)) do |node|
          next unless node.is_a?(Ruby::Prism::ConstantWriteNode) && node.name == :COMMANDS

          each_node(node.value) { |n| (s = string(n)) && !s.start_with?("-") && out[s] = 2 }
        end
      end
      ruby_files(root).grep(%r{\Aagents/}).each do |rel|
        each_node(parse(root, rel)) do |node|
          next unless node.is_a?(Ruby::Prism::CallNode) && node.name == :add_command

          name = string(node.arguments&.arguments&.first)
          out[name] = 3 if name
        end
      end
      out
    end

    def commands(root)
      code = code_commands(root)
      COMMANDS.flat_map do |c|
        if !code.key?(c.name) then ["#{c.name}: no such command in the code"]
        elsif code[c.name] != c.layer then ["#{c.name}: the code has it in layer #{code[c.name]}"]
        else []
        end
      end + (code.keys - COMMANDS.map(&:name)).map { "#{_1}: a command in the code, not in the facts" }
    end

    def env(root)
      named = files(root).flat_map { File.read(File.join(root, _1)).scan(/\bRWS_[A-Z][A-Z_]*[A-Z]\b/) }.uniq
      known = ENV_VARS.map(&:name)
      (named - known).map { "#{_1}: read by the code, not in the facts" } +
        (known - named).map { "#{_1}: in the facts, not in the code" }
    end

    TOP = %w[bin core agents test box docs experiments .rws .github].freeze

    # Each line of the current docs: the doc, the line number, the line and the line before it.
    def doc_lines(root)
      CURRENT_DOCS.flat_map do |doc|
        file = File.join(root, doc)
        lines = File.file?(file) ? File.readlines(file) : []
        lines.each_with_index.map { |line, i| [doc, i + 1, line, i.positive? ? lines[i - 1] : ""] }
      end
    end

    PATH = %r{(?<![\w./~$-])((?:#{TOP.map { Regexp.escape(_1) }.join('|')})/[\w./<>*-]*)}
    TOP_FILE = /`(#{TOP_FILES.map { Regexp.escape(_1) }.join('|')})`/

    # Every path of the repository a current doc names, in backticks or bare, that does not exist. A path with a
    # placeholder (<x>, *, ...) is checked up to it; a step's name such as core/S3 is no path.
    def paths(root)
      doc_lines(root).flat_map do |doc, n, line, before|
        found = line.scan(PATH).flatten + line.scan(TOP_FILE).flatten
        found.filter_map do |path|
          path = path.sub(/[<*].*\z/, "").sub(/\.+\z/, "")
          next if path.end_with?("/") && path.count("/") == 1 && TOP.include?(path.chomp("/"))
          next if NOT_PATHS.key?(path) || path.match?(%r{\A\w+/[A-Z]+\d+\z})

          exists = File.exist?(File.join(root, path)) || Dir.glob("#{path}*", base: root).any?
          if REMOVED.include?(path)
            next "#{doc}:#{n} names #{path} as removed, and it exists" if exists
            said = (before + line).match?(REMOVED_WORDS)
            next said ? nil : "#{doc}:#{n} names #{path}, which was removed, on a line that does not say so"
          end
          "#{doc}:#{n} names #{path}, which does not exist" unless exists
        end
      end
    end

    # A current doc that names a Ruby version other than .ruby-version's, or an earlier CRuby branch, on a line that
    # does not place it in the past.
    def state(root)
      version = File.read(File.join(root, ".ruby-version")).strip if File.file?(File.join(root, ".ruby-version"))
      build = File.join(root, "box/build-ruby")
      branch = File.file?(build) ? File.read(build)[/switch (?:-c )?([\w-]+)/, 1] : nil
      doc_lines(root).flat_map do |doc, n, line|
        next [] if line.match?(PAST_WORDS)

        olds = line.scan(/(?:\bv|\bRuby |\bCRuby |pinned to )(\d+\.\d+\.\d+)\b/).flatten.uniq.reject { _1 == version }
                   .select { _1.start_with?("4.") }
        olds.map { "#{doc}:#{n} names Ruby #{_1} as current; .ruby-version is #{version}" } +
          line.scan(BRANCHES).uniq.reject { _1 == branch }
              .map { "#{doc}:#{n} names the branch #{_1} as current; box/build-ruby builds #{branch}" }
      end
    end

    # A row of a current doc's table of decisions (| D-0008 | ... |) that states what a later decision replaced: the
    # whole decision, or the part a later decision names in its `replaces`.
    def decisions(root)
      return [] unless defined?(::Decisions)

      doc_lines(root).flat_map do |doc, n, line|
        id = line[/\A\| (D-\d{4}) \|/, 1] or next []
        d = ::Decisions.all.find { _1.id == id } or next ["#{doc}:#{n} lists #{id}, which is no decision"]
        text = line.downcase
        gone = d.replaced_by.select { |_, part| part == "all of it" || text.include?(part.downcase) }
        gone = { "status" => d.status } if gone.empty? && d.status == "superseded"
        gone.map { |by, part| "#{doc}:#{n} lists #{id} as binding; #{by} replaced #{part == 'all of it' ? 'it' : part}" }
      end
    end

    # Every "design N", "design N.M" or "design N TX" the code cites must be a section of docs/design/rws-design.md.
    def sections(root)
      doc = File.join(root, "docs/design/rws-design.md")
      return [] unless File.file?(doc)

      heads = File.read(doc).scan(/^#+ (\d+(?:\.\d+)*)\.? /).flatten
      threats = File.read(doc).scan(/^\| (T\d+) \|/).flatten
      files(root).flat_map do |rel|
        File.read(File.join(root, rel)).each_line.with_index(1).flat_map do |line, n|
          line.scan(/\bdesign (\d+(?:\.\d+)*)(?: (T\d+))?/).filter_map do |section, threat|
            next "#{rel}:#{n} cites design #{section}, which is no section" unless heads.include?(section)
            next "#{rel}:#{n} cites design #{section} #{threat}, which is no threat" if threat && !threats.include?(threat)
          end
        end
      end
    end
  end
end
