# frozen_string_literal: true

require "test_helper"
require "support/guest_helper"
require "rax/session"

module Rax
  # Persistence and restore (design 8, 13) through the session, with real guests and a temporary $RAX_HOME.
  class SessionTest < Minitest::Test
    include GuestHelper

    def setup
      make_dirs
      @home = File.join(@root, "home")
      @sessions = []
    end

    def teardown
      @sessions.each(&:close)
      remove_dirs
    end

    def open_session(**over)
      s = Session.new(project: @project, home: @home, limits: test_limits(**over))
      @sessions << s
      s
    end

    def reopen(session)
      session.close
      @sessions.delete(session)
      open_session
    end

    def value(reply) = reply.text[/^=> (.*?)(?: \([^()]*\))?$/, 1]

    def test_a_turn_returns_its_observation
      s = open_session
      r = s.run("x = File.read('a.txt')\nx.upcase")
      refute r.error
      # A slow machine adds the time the session's image took (over 100 ms), and nothing else.
      assert_match(/\Aturn 1 ok in [\d.]+ ms\n=> "HELLO\\n" \(String, 6 B\)\nassigned: x \(String, 6 B\)(\nsaving the session took [\d.]+ ms)?\z/, r.text)
    end

    # The guest has all of Prism (its visitors load at boot in the root box) and can make a box of its own.
    def test_prism_visitors_and_a_box_inside_the_guest
      s = open_session
      r = s.run(<<~RUBY)
        v = Class.new(Prism::Visitor) { def visit_integer_node(n) = ((@ints ||= []) << n.value; super) }.new
        Prism.parse("a = 1 + 2").value.accept(v)
        [v.instance_variable_get(:@ints), Prism::Dispatcher.name, Ruby::Box.new.eval("1 + 2")]
      RUBY
      refute r.error, r.text
      assert_equal '[[1, 2], "Prism::Dispatcher", 3]', value(r)
    end

    # Code answers from Prism over the project's Ruby, and renames a method without touching a longer name or a string.
    def test_code_queries_and_rename
      FileUtils.mkdir_p(File.join(@project, "app"))
      File.write(File.join(@project, "app/a.rb"), <<~RUBY)
        class A
          def fetch_user(id) = id # TODO: cache
          def fetch_user_count = 0
          def run = fetch_user(1) + Settings.get("fetch_user").size
        end
      RUBY
      File.write(File.join(@project, "app/b.rb"), "B = A.new.fetch_user(2)\n")
      s = open_session
      r = s.run("puts Code.defs(:fetch_user), Code.calls(:fetch_user), Code.consts(:Settings), Code.comments(/TODO/)")
      refute r.error, r.text
      assert_includes r.text, "1 hit in 1 of 2 .rb files read\napp/a.rb:2 def fetch_user(id) = id # TODO: cache"
      assert_includes r.text, "2 hits in 2 of 2 .rb files read\napp/a.rb:4 def run"
      assert_includes r.text, "app/b.rb:1 B = A.new.fetch_user(2)"
      assert_includes r.text, "app/a.rb:4 def run = fetch_user(1) + Settings.get"
      assert_includes r.text, "app/a.rb:2 # TODO: cache"
      r = s.run('Code.rename(:fetch_user, :find_user, under: "app").size')
      assert_equal "3", value(r)
      assert_equal <<~RUBY, File.read(File.join(@project, "app/a.rb"))
        class A
          def find_user(id) = id # TODO: cache
          def fetch_user_count = 0
          def run = find_user(1) + Settings.get("fetch_user").size
        end
      RUBY
      assert_equal "B = A.new.find_user(2)\n", File.read(File.join(@project, "app/b.rb"))
      assert_equal "1", value(s.run("Code.defs(:find_user).size")) # the changed files are read again
    end

    # A reply frame larger than a pipe's buffer (the snapshot of a big value) must arrive whole: fd 4 can be
    # non-blocking, where one syswrite writes only part of it.
    def test_a_big_value_comes_back_in_one_frame
      s = open_session
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      r = s.run("big = Array.new(200) { |i| i.to_s * 5000 }\nbig.sum(&:bytesize)")
      refute r.error, r.text
      assert_match(/\Aturn 1 ok/, r.text)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
      assert_match(/=> 200 /, s.run("big.size").text)
    end

    def test_rax_files_load_in_order_and_a_failing_one_is_reported
      dir = File.join(@project, ".rax")
      Dir.mkdir(dir)
      File.write(File.join(dir, "a.rb"), "A_LIST = [1, 2]\n")
      File.write(File.join(dir, "b.rb"), "x = 1\nraise 'broken knowledge'\n")
      File.write(File.join(dir, "c.rb"), "def total = A_LIST.sum\n")
      File.write(File.join(dir, "notes.md"), "not Ruby\n")
      s = open_session
      r = s.run("[total, defined?(x)]")
      assert_match(/\Aloaded .rax: a.rb, c.rb\nnot loaded: .rax\/b.rb:2: RuntimeError: broken knowledge\nturn 1 ok/, r.text)
      assert_equal "[3, nil]", value(r)
      assert_equal "[3]", value(s.run("[A_LIST.sum]"))
    end

    # A module a .rax file defines is the project's knowledge, loaded again before every restore: the session's
    # image holds only what the turns made, and loads with no loss (CRuby names a loaded file's modules as at the top
    # level, and the image takes the box that loaded it for the top level).
    def test_a_rax_module_and_the_session_survive_a_restart
      dir = File.join(@project, ".rax")
      Dir.mkdir(dir)
      File.write(File.join(dir, "k.rb"), "module K\n  D = Data.define(:x)\n  @all = [D.new(x: 1)]\n  def self.all = @all\nend\n")
      s = open_session
      r = s.run("y = K.all.size\n[K.name, K::D.name]")
      assert_equal '["K", "K::D"]', value(r)
      refute_match(/not kept/, r.text)
      r = reopen(s).run("y + K.all.size")
      refute_match(/not restored/, r.text)
      assert_equal "2", value(r)
    end

    def test_a_rax_file_that_hangs_is_stopped_and_the_session_goes_on
      dir = File.join(@project, ".rax")
      Dir.mkdir(dir)
      File.write(File.join(dir, "loop.rb"), "loop { }\n")
      s = open_session(soft_ms: 500, hard_extra_ms: 1000)
      r = s.run("1 + 1")
      assert_match(/not loaded: .rax: loading passed its time budget\nturn 1 ok/, r.text)
      assert_equal "2", value(r)
    end

    def test_a_rax_that_is_not_a_directory_stops_the_session
      File.symlink(@outside, File.join(@project, ".rax"))
      s = open_session
      r = s.run("1")
      assert r.error
      assert_match(/\.rax is not a directory/, r.text)
    end

    def test_the_project_gets_a_rax_directory_the_guest_can_write
      s = open_session
      s.run("File.write('.rax/k.rb', 'K = 1')")
      assert_equal "K = 1", File.read(File.join(@project, ".rax/k.rb"))
    end

    def test_writes_are_listed_and_undone_turn_by_turn
      Dir.mkdir(File.join(@project, ".git"))
      File.write(File.join(@project, "b.txt"), "one\ntwo\n")
      s = open_session
      r = s.run("File.write('a.txt', \"hello\\nworld\\n\"); File.write('new.rb', 'x = 1'); File.delete('b.txt')\n" \
                "File.write('.git/HEAD', 'x') rescue $!.class")
      assert_match(/=> Errno::EACCES/, r.text)
      assert_includes r.text, "files written: a.txt (+1 -0), new.rb (new, +1), b.txt (deleted, -2)"
      r = s.run("File.write('a.txt', 'third')")
      assert_includes r.text, "files written: a.txt (+1 -2)"
      assert_equal "turn 2 undone: a.txt", s.undo.text
      assert_equal "hello\nworld\n", File.read(File.join(@project, "a.txt"))
      s = reopen(s)
      assert_equal "turn 1 undone: a.txt, new.rb, b.txt", s.undo.text
      assert_equal "hello\n", File.read(File.join(@project, "a.txt"))
      assert_equal "one\ntwo\n", File.read(File.join(@project, "b.txt"))
      refute File.exist?(File.join(@project, "new.rb"))
      assert_equal "no turn has writes left to undo", s.undo.text
    end

    # Procs keep the locals they close over, shared as before: the top level's, a block's, a method's.
    def test_procs_and_default_procs_survive_a_restart
      s = open_session
      first = s.run("rate = 2\ndouble = ->(x) { x * rate }\ngroups = Hash.new { |h, k| h[k] = [] }\ngroups[:a] << 1\n" \
                    "[1].each { |i| @inner = -> { i } }\ndef counter = (n = 0; [-> { n += 1 }, -> { n }])\n" \
                    "inc, get = counter\ninc.()\nnil")
      refute_match(/not kept across restarts/, first.text)
      s = reopen(s)
      assert_equal "[6, [1], [], 3, 1, 2, 2]",
                   value(s.run("rate = 3\n[double.(2), groups[:a], groups[:b], double.(1), @inner.(), inc.(), get.()]"))
    end

    def test_kept_notes_survive_a_restart_and_reach_the_hook
      s = open_session
      s.run("keep 'the parser lives in lib/p.rb'; keep 'drop me'; keep 'drop me', drop: true")
      s = reopen(s)
      assert_equal '["the parser lives in lib/p.rb"]', value(s.run("keep"))
      require "rax/hook"
      summary = Hook.summary(JSON.parse(File.read(File.join(s.store.dir, "index.json"))))
      assert_includes summary, "Notes kept with `keep`:\n- the parser lives in lib/p.rb\n"
    end

    # The record of the work reaches the guest as Work, steps inside the project only, and again after a restart.
    def test_the_guest_reads_the_record_of_the_work
      require "rax/work"
      Dir.mkdir(File.join(@project, ".git"))
      record = lambda do |input|
        Work.record({ "cwd" => @project, "session_id" => "s1", **input }, home: @home)
      end
      record.call("hook_event_name" => "UserPromptSubmit", "prompt" => "Count the lines of a.txt.")
      record.call("hook_event_name" => "PostToolUse", "tool_name" => "Read",
                  "tool_input" => { "file_path" => File.join(@project, "a.txt") }, "tool_response" => "hello\n")
      record.call("hook_event_name" => "PostToolUse", "tool_name" => "Read",
                  "tool_input" => { "file_path" => @secret }, "tool_response" => "rax-test-secret\n")
      s = open_session
      assert_equal '[[1, 2], "Count the lines of a.txt.", "hello\n", ["a.txt"]]',
                   value(s.run("[Work.steps.map(&:id), Work.prompts.first.text, Work[2].output, Work.files]"))
      assert_equal "nil", value(s.run("Work.find(/rax-test-secret/).first"))
      record.call("hook_event_name" => "UserPromptSubmit", "prompt" => "And now b.")
      assert_equal "[1, 2, 4]", value(s.run("Work.steps.map(&:id)"))
      s = reopen(s)
      assert_equal "[1, 2, 4]", value(s.run("Work.steps.map(&:id)"))
      assert s.run("Work.define_singleton_method(:steps) { [] }").error
    end

    def test_writes_of_a_killed_turn_can_be_undone
      s = open_session(soft_ms: 200, hard_extra_ms: 500)
      r = s.run("File.write('a.txt', 'changed')\nloop { begin; sleep; rescue Exception; end }")
      assert r.error
      assert_includes r.text, "files written: a.txt"
      assert_equal "turn 1 undone: a.txt", s.undo.text
      assert_equal "hello\n", File.read(File.join(@project, "a.txt"))
    end

    def test_a_syntax_error_does_not_reach_the_guest_or_use_a_turn
      s = open_session
      r = s.run("def f(")
      assert r.error
      assert_match(/\Aturn 1 not run: syntax error/, r.text)
      refute s.guest_alive?
      assert_match(/\Aturn 1 ok/, s.run("1").text)
    end

    DEFINITIONS = <<~RUBY
      require "set"
      def helper(x) = x * 2
      class Box
        attr_reader :v
        def initialize(v) = @v = v
      end
      module Fmt; def self.show(b) = "<\#{b.v}>"; end
      class << self; def on_main = :main; end
      alias helper2 helper
      LIMIT = 7
      Point = Struct.new(:x, :y)
      Pair = Data.define(:a, :b)
      %i[one two].each { |n| define_method(n) { n } }
    RUBY

    VALUES = <<~RUBY
      i = 1; f = 1.5; s = "str"; sym = :sym; arr = [1, [2]]; h = { "k" => [1] }; r = (1..3); rat = 3r; c = Complex(1, 2)
      t = Time.at(0).utc; set = Set[1, 2]; box = Box.new(3); pt = Point.new(1, 2); pair = Pair.new(a: 1, b: 2)
      big = 2**100; n = nil; yes = true; re = /ab+/i; @ivar = { a: 1 }; KEPT = [1, 2]
      fn = -> { 1 }; counts = Hash.new { |hh, k| hh[k] = 0 }; io = $stdout
      nil
    RUBY

    CHECK = "[helper(2), Fmt.show(box), on_main, helper2(3), LIMIT, pt.x, pair.b, one, two, i, f, s, sym, arr, h, r, " \
            "rat, c, t.year, set.size, big, n, yes, re.source, @ivar, KEPT, fn.(), counts[:new], defined?(io)]"
    EXPECTED = '[4, "<3>", :main, 6, 7, 1, 2, :one, :two, 1, 1.5, "str", :sym, [1, [2]], {"k" => [1]}, 1..3, (3/1), ' \
               '(1+2i), 1970, 2, 1267650600228229401496703205376, nil, true, "ab+", {a: 1}, [1, 2], 1, 0, nil]'

    def test_definitions_and_values_survive_a_restart
      s = open_session
      refute s.run(DEFINITIONS).error
      r = s.run(VALUES)
      assert_match(/^not kept across restarts: io \(IO cannot be kept\)$/, r.text)
      s = reopen(s)
      r = s.run(CHECK)
      assert_match(/\Arestored session: 2 turns, \d+ methods, \d+ modules, \d+ values \([\d.]+ ms\)\nnot restored: io \(not kept\)\nturn 3 ok/, r.text)
      assert_equal EXPECTED, value(r)
    end

    def test_a_kill_restores_the_end_of_the_previous_turn
      s = open_session(memory_bytes: 256 * MiB)
      s.run("def keep = :kept\nkept = [1]")
      r = s.run("lost = 1\ndef gone = 1\na = []; loop { a << ('x' * 10_000_000) }")
      assert r.error
      assert_match(/\Aturn 2 killed: it allocated past the memory limit\nthe turn's changes are lost; the session was restored to the end of turn 1/, r.text)
      assert_match(/restored session: 2 turns, 1 methods, 0 modules, 1 values/, r.text)
      assert_equal '[:kept, [1], nil, nil]', value(s.run("[keep, kept, defined?(lost), defined?(gone)]"))
    end

    def test_the_driver_cannot_be_redefined
      s = open_session
      r = s.run("x = 1\nRax::Driver.define_singleton_method(:run) { |f| { 't' => 'result', 'turn' => 999 } }")
      assert_match(/\Aturn 1 error.*\nFrozenError: /, r.text)
      assert_equal "1", value(s.run("x"))
    end

    # The image holds the code of the project's files the session loaded, as it was when they were loaded.
    def test_code_from_a_project_file_is_kept_with_the_session
      File.write(File.join(@project, "lib.rb"), "class Lib; def self.name_of = :lib; end\n")
      s = open_session
      s.run("require_relative File.join(PROJECT, 'lib.rb')\ndef ok = 1")
      File.delete(File.join(@project, "lib.rb"))
      s = reopen(s)
      r = s.run("[ok, Lib.name_of]")
      refute_match(/not restored/, r.text)
      assert_equal "[1, :lib]", value(r)
    end

    def test_a_definition_that_needs_a_value_is_retried_after_the_snapshot
      s = open_session
      s.run("base = 10")
      s.run("SCALE = base * 2")
      s = reopen(s)
      r = s.run("SCALE")
      refute_match(/not restored/, r.text)
      assert_equal "20", value(r)
    end

    def test_a_missing_image_is_reported_and_the_session_starts_empty
      s = open_session
      s.run("def f = 1\nv = 2")
      s.close
      @sessions.delete(s)
      Dir.glob(File.join(Store.new(@home, @project).dir, "snapshots", "*")).each { File.delete(_1) }
      s = open_session
      r = s.run("[defined?(f), defined?(v)]")
      assert_match(/^the image of turn 1 is missing: nothing from the session's turns was restored$/, r.text)
      assert_equal "[nil, nil]", value(r)
    end

    def test_a_torn_journal_line_is_cut_and_the_session_opens
      s = open_session
      s.run("def f = 1")
      s.close
      @sessions.delete(s)
      journal = File.join(Store.new(@home, @project).dir, "journal.jsonl")
      File.open(journal, "ab") { _1.write('{"v":1,"n":') }
      s = open_session
      assert_equal "1", value(s.run("f"))
      assert(Journal.read(Store.new(@home, @project).dir).any? { _1["t"] == "tail_truncated" })
    end

    def test_only_one_session_owns_the_project_and_the_other_is_ephemeral
      owner = open_session
      owner.run("x = 1")
      other = open_session
      assert other.ephemeral?
      r = other.run("y = x + 1")
      assert_match(/\Aephemeral session: /, r.text)
      assert_match(/turn 2 ok/, r.text)
      journal = Journal.read(owner.store.dir)
      assert_equal 1, journal.count { _1["t"] == "turn_end" }, "the ephemeral session wrote to the store"
      assert_equal "nil", value(owner.run("defined?(y)"))
    end

    def test_the_lock_passes_to_the_next_session_once_the_owner_exits
      owner = open_session
      owner.close
      @sessions.delete(owner)
      refute open_session.ephemeral?
    end

    def test_reset_archives_the_session_and_starts_empty
      s = open_session
      s.run("x = 1\nFile.write('f', 'y')")
      r = s.reset
      refute r.error
      archive = r.text[/old one is in (.*)\z/, 1]
      assert_equal 1, Dir.glob(File.join(archive, "edits", "*", "index")).size
      assert_equal "y", File.read(File.join(@project, "f"))
      r = s.run("defined?(x)")
      assert_match(/\Aturn 1 ok/, r.text)
      assert_equal "nil", value(r)
    end

    def test_the_index_summarises_the_session
      s = open_session
      s.run("def helper(a) = a\nclass Box; end\nitems = [1, 2]\nio = $stdout")
      index = JSON.parse(File.read(File.join(s.store.dir, "index.json")))
      assert_equal 1, index["turns"]
      assert_equal [{ "name" => "items", "class" => "Array", "size" => "2 items" }, { "name" => "io", "class" => "IO", "size" => nil }], index["values"]
      assert_equal [{ "name" => "Object#helper", "arity" => 1, "at" => "turn-0001.rb:1" }], index["methods"]
      assert_equal [{ "name" => "Box", "kind" => "class", "at" => "turn-0001.rb:2" }], index["modules"]
      assert_equal ["io"], index["losses"].map { _1["name"] }
    end

    def test_store_files_are_private
      s = open_session
      s.run("x = 1")
      dir = s.store.dir
      assert_equal 0o700, File.stat(dir).mode & 0o777
      %w[journal.jsonl index.json project.json lock].each { assert_equal 0o600, File.stat(File.join(dir, _1)).mode & 0o777, _1 }
      Dir.glob(File.join(dir, "{blobs,snapshots}", "*")).each { assert_equal 0o600, File.stat(_1).mode & 0o777, _1 }
    end

    def test_a_turn_timeout_lowers_but_never_raises_the_soft_budget
      s = open_session(soft_ms: 400)
      r = s.run("sleep 2", timeout_s: 30)
      assert_match(/\Aturn 1 timeout/, r.text)
      assert_match(/soft time budget of 400 ms/, r.text)
    end
  end
end
