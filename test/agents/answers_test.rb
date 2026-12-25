# frozen_string_literal: true

require "test_helper"
require "support/guest_helper"
require "json"
require "rws/session"
require "rws/agent/observation"

module RWS
  module Agent
    # What `rws` answers so that nobody has to look again: the lines a turn changed, the shape of new data, values that
    # are older than their files; and large plain data, kept beside the image and loaded when a turn uses it.
    class AnswersTest < Minitest::Test
      include GuestHelper

      def setup
        make_dirs
        @home = File.join(@root, "home")
        @session = open_session
      end

      def teardown
        @session.close
        remove_dirs
      end

      def open_session(**over) = Session.new(project: @project, home: @home, limits: test_limits(**over))

      def reopen(**over)
        @session.close
        @session = open_session(**over)
      end

      def say(code)
        @last = @session.run(code)
        Observation.render(@last, @session.limits)
      end

      # The value, of a turn that must work.
      def value(code)
        text = say(code)
        assert_equal "ok", @last.status, text
        @last.value["text"]
      end

      def packs = Snapshot.load(File.binread(Dir[File.join(@home, "projects/*/snapshots/*.bin")].max)).packs

      BIG = "rows = Array.new(3000) { |i| { 'id' => i, 'name' => \"n\#{i % 3}\", 'tags' => [i] } }; nil"

      # ---- the lines a turn changed

      def test_the_same_change_in_many_files_is_said_once
        15.times { |i| File.write(File.join(@project, "f#{i}.rb"), "x\nold_name(#{i})\n") }
        text = say("Dir['f*.rb'].each { |f| File.write(f, File.read(f).sub('old_name', 'new_name')) }.size")
        assert_match(/^files written: 15 changed \(\+15 -15\): f0\.rb, f1\.rb, f10\.rb, f11\.rb, f12\.rb and 10 more$/, text)
        assert_includes text, "15 times in 15 files \"old_name\" -> \"new_name\", first f0.rb:2\n  - old_name(0)\n  + new_name(0)\n"
      end

      def test_an_edit_is_not_repeated_but_what_came_with_it_is
        text = say("edit('a.txt', 'hello', 'one')\nedit('a.txt', 'one', 'two')")
        assert_includes text, "files written: a.txt (+1 -1)\nturn 1 ok"
        text = say("edit('a.txt', 'two', 'three')\nFile.write('a.txt', File.read('a.txt') + 'more')")
        assert_includes text, "files written: a.txt (+2 -1)\na.txt:1\n  - two\n  + three\n  + more\n"
      end

      def test_a_long_change_is_cut
        say("File.write('long.txt', Array.new(500) { |i| \"line \#{i} \#{'x' * 300}\" }.join(\"\\n\"))")
        text = say("File.write('long.txt', Array.new(500) { |i| \"other \#{i * 7} \#{i} \#{'y' * 300}\" }.join(\"\\n\")); nil")
        assert_operator text.size, :<, 3000
        assert_match(/\.\.\. and \d+ more changes$/, text)
      end

      # ---- the shape of new data

      def test_the_shape_of_new_data
        text = say("rows = Array.new(200) { |i| { 'id' => i, 'kind' => %w[a b][i % 2], at: i.odd? ? 1.5 : nil }.merge(i < 50 ? { 'x' => :y } : {}) }; nil")
        assert_includes text, 'rows: [{"id" => Integer 0..199, "kind" => "a"/"b", at: nil in 50% | Float 1.5 in 50%, "x" => :y in 25%}, ...]'
        assert_includes say("again = rows.map(&:dup); nil"), 'again: [{"id", "kind", ... as in rows}, ...]'
        assert_includes say("by = rows.group_by { _1['id'] % 40 }; nil"), 'by: {Integer 0..39 => [{"id", "kind", ... as in rows}, ...] of 5}'
        refute_match(/^few:/, say("few = [1, 2, 3]"))
      end

      # A shape is a help: nothing the values do may break the turn.
      def test_a_value_that_misbehaves_has_no_shape
        text = say("class Odd; def inspect = raise; def hash = raise; def ==(*) = raise; end\nodd = Array.new(30) { Odd.new }; nan = Array.new(30) { Float::NAN }; deep = []; 30.times { deep << deep }; nil")
        assert_equal "ok", @last.status, text
        assert_match(/^odd: \[Odd, \.\.\.\]$/, text)
        assert_match(/^nan: \[Float, \.\.\.\]$/, text)
      end

      # It must not load io/console, which the box refuses.
      def test_pp_prints
        text = say("pp({ 'a' => 1 }); pp Array.new(30) { 'word' }; require 'stringio'; PP.pp([1], StringIO.new).string")
        assert_equal "ok", @last.status, text
        lines = @last.stdout.lines(chomp: true)
        assert_equal ['{"a" => 1}', '["word",', ' "word",'], lines.first(3)
        assert_equal '"[1]\\n"', @last.value["text"]
        assert_equal '"[1]\\n"', value("[1].pretty_inspect")
      end

      # ---- values older than their files

      def test_a_value_older_than_its_file_is_named
        value("lines = File.readlines('a.txt'); n = lines.size")
        refute_match(/older/, say("lines"))
        File.write(File.join(@project, "a.txt"), "hello\nworld\n")
        assert_match(/^lines is older than what it was made from: a\.txt changed since$/, say("lines"))
        assert_match(/^n is older/, say("n + 1")) # made from lines
        reopen
        assert_match(/^lines is older/, say("lines.size"))
        refute_match(/older/, say("lines = File.readlines('a.txt'); lines.size"))
        refute_match(/older/, say("lines"))
      end

      def test_a_file_the_turn_wrote_itself_makes_nothing_old
        say("text = 'x'; File.write('out.txt', text); File.read('out.txt')")
        File.write(File.join(@project, "out.txt"), "changed")
        refute_match(/older/, say("text"))
      end

      def test_a_name_no_file_can_have_does_not_stop_the_guest
        assert_equal "ArgumentError", value("(File.read(\"a\\0b\") rescue $!.class)")
        assert_equal "2", value("1 + 1")
      end

      # ---- large plain data

      def test_a_new_guest_loads_large_data_when_a_turn_uses_it
        say(BIG)
        say("small = [1, 'two']")
        assert_equal 1, packs.size
        kept = packs
        reopen
        assert_equal '[1, "two"]', value("small")
        assert_equal kept, packs # neither loaded nor written again
        assert_equal '{"id" => 2999, "name" => "n2", "tags" => [2999]}', value("rows.last")
        assert_equal kept, packs
        assert_includes @session.run("1").then { JSON.parse(File.read(Dir[File.join(@home, "projects/*/index.json")][0]))["values"].map { |v| v["name"] } }, "rows"
      end

      def test_values_that_share_objects_still_share_them
        say(BIG)
        say("first = rows.first(10); ids = rows.to_h { [_1['id'], _1] }; nil")
        say("Pair = Struct.new(:a); other = Array.new(6000) { |i| [i] }; nil")
        reopen
        assert_equal "[true, true]", value("[first[0].equal?(rows[0]), ids[5].equal?(rows[5])]")
        value("rows[0]['tags'] << 'new'; ids[5]['name'] = 'set'")
        reopen
        assert_equal '[[0, "new"], "set", [5999]]', value("[first[0]['tags'], rows[5]['name'], other.last]")
      end

      # An object, a proc or a class that holds part of the data: all of it stays in the image, where that is kept.
      def test_data_held_by_what_is_not_plain_stays_shared
        say(BIG)
        say("Holder = Struct.new(:row)\nholder = Holder.new(rows[7])\nmine = rows[8]\nget = -> { mine }\nclass Keep; class << self; attr_accessor :row; end; end\nKeep.row = rows[9]\nnil")
        assert_empty packs
        reopen
        assert_equal "[true, true, true]", value("[holder.row.equal?(rows[7]), get.call.equal?(rows[8]), Keep.row.equal?(rows[9])]")
      end

      def test_code_that_does_not_name_the_data_still_finds_it
        say(BIG)
        reopen
        assert_equal "3000", value("eval('ro' + 'ws').size")
        reopen
        assert_equal "3000", value("binding.local_variable_get(:rows).size")
        say("count = -> { rows.size }")
        reopen
        assert_equal "3000", value("count.call")
        say("count = nil; def rows_of_top = TOPLEVEL_BINDING.local_variable_get(:rows).size")
        reopen
        assert_equal "3000", value("rows_of_top")
        say("@kept = rows.map(&:dup)\ndef kept = @kept.size")
        reopen
        assert_equal "3000", value("kept")
      end

      def test_frozen_data_times_and_encodings_come_back_as_they_were
        say(BIG)
        say("times = Array.new(3000) { |i| Time.at(i, 123_456_789, :nsec).utc }\nkeys = rows.map { _1['name'] }.tally.keys * 2000\n" \
            "fixed = Array.new(3000) { |i| [i, \"é\#{i}\".b.force_encoding('ISO-8859-1')].freeze }.freeze\nloose = Hash.new(0).merge(rows.to_h { [_1['id'], 1.5] })\nnil")
        reopen
        assert_equal "[1970-01-01 00:00:01.123456789 UTC, false, true, true, \"ISO-8859-1\", false, 0]",
                     value("[times[1], keys[0].frozen?, fixed.frozen?, fixed[2].frozen?, fixed[2][1].encoding.name, fixed[2][1].frozen?, loose['none']]")
      end

      def test_data_with_a_default_proc_or_a_loop_comes_back
        say("groups = Hash.new { |h, k| h[k] = [] }; 6000.times { groups[_1 % 7] << _1 }\nring = Array.new(6000) { [_1] }; ring << ring; nil")
        reopen
        assert_equal "[[], 858, true]", value("[groups[:new], groups[0].size, ring.last.equal?(ring)]")
      end

      def test_data_that_is_set_anew_or_removed
        say(BIG)
        reopen
        value("rows = 'gone'")
        assert_empty packs
        reopen
        assert_equal '"gone"', value("rows")
      end

      def test_a_failed_turn_keeps_what_it_changed
        say(BIG)
        say("rows.pop; raise 'stop'")
        reopen
        assert_equal "2999", value("rows.size")
      end

      def test_a_first_turn_that_fails_keeps_its_data
        assert_match(/^RuntimeError: stop$/, say("#{BIG.delete_suffix('; nil')}; raise 'stop'"))
        assert_equal "error", @last.status
        assert_equal "3000", value("rows.size")
        reopen
        assert_equal "3000", value("rows.size")
      end

      # A timeout stops the code, not what it had already done to the data.
      def test_a_turn_that_ran_out_of_time_keeps_what_it_changed
        reopen(soft_ms: 300)
        say(BIG)
        say("rows.pop; sleep")
        assert_equal "timeout", @last.status
        reopen
        assert_equal "2999", value("rows.size")
      end

      def test_data_past_the_cap_is_a_loss
        @session.close
        @session = open_session(snapshot_bytes: 50_000)
        assert_match(/not kept across restarts: .*rows/, say(BIG))
      end

      # ---- values a turn wrote to

      # A string that becomes a Hash key is only read: `changed` would tell the model something false.
      def test_data_whose_strings_became_hash_keys_is_not_changed
        say("rows = Array.new(3) { |i| { 'svc' => %w[ab cd][i % 2] * 3, 'long' => 'x' * 5000 } }; nil")
        ["rows.group_by { _1['svc'] }.size", "rows.to_h { [_1['long'], 1] }.size", "rows.each { |r| -r['svc'] }.size", "Set.new(rows.map { _1['long'] }).size"]
          .each { refute_match(/^changed:/, say(_1), _1) }
        assert_match(/^changed: rows/, say("rows.group_by { _1['svc'] }; rows[0]['svc'].setbyte(0, 65); nil"))
        assert_match(/^changed: rows/, say("rows[1]['long'] << 'y'; rows.group_by { _1['long'] }; nil"))
      end

      # ---- global variables

      def test_a_global_variable_is_a_value_like_any_other
        text = say(BIG.sub("rows", "$rows").sub("; nil", "; $n = File.read('a.txt').size; $never; nil"))
        assert_match(/^assigned: \$n \(Integer\), \$rows \(Array, 3000 items\)$/, text)
        assert_match(/^\$rows: \[{"id" => Integer/, text)
        assert_equal 1, packs.size
        assert_match(/^changed: \$rows/, say("$rows.pop; nil"))
        say("$small = [$rows[5], -> { $n }]; def size_of_rows = $rows.size")
        reopen
        assert_equal "[2999, 6, true, 6]", value("[size_of_rows, $n, $small[0].equal?($rows[5]), $small[1].call]")
        refute_match(/__rws/, value("instance_variables"))
        File.write(File.join(@project, "a.txt"), "longer than before")
        assert_match(/^\$n is older than what it was made from: a\.txt/, say("$n"))
        say("$n = nil")
        reopen
        assert_equal "nil", value("$n")
      end

      def test_a_global_that_cannot_be_kept_is_named
        assert_match(/not kept across restarts: \$file/, say("$file = File.open('a.txt'); nil"))
      end

      # ---- constants

      def test_large_data_in_a_constant_is_a_pack
        say(BIG.sub("rows", "ROWS"))
        say("first = ROWS.first; FEW = [1]; def rows_there = ROWS.size")
        assert_equal 1, packs.size
        kept = packs
        reopen
        assert_equal "[3000, true, [1]]", value("[rows_there, first.equal?(ROWS[0]), FEW]")
        assert_equal kept, packs
        say("ROWS << 1; nil")
        reopen
        assert_equal "3001", value("ROWS.size")
        assert_equal "2", value("Object.send(:remove_const, :ROWS); ROWS = [1, 2]; ROWS.size")
        reopen
        assert_equal "[1, 2]", value("ROWS")
      end

      # Whatever a .rws file sets is what the file says now, not what it said when the session was saved.
      def test_what_a_knowledge_file_sets_is_loaded_from_the_file
        file = "TABLE = Array.new(6000) { [%d] }\n$limit = [%d]\n"
        FileUtils.mkdir_p(File.join(@project, ".rws"))
        File.write(File.join(@project, ".rws/t.rb"), format(file, 1, 1))
        reopen
        assert_equal "[[1], [1]]", value("[TABLE[0], $limit]")
        assert_empty packs
        File.write(File.join(@project, ".rws/t.rb"), format(file, 2, 2))
        reopen
        assert_equal "[[2], [2]]", value("[TABLE[0], $limit]")
      end

      # ---- what the next session is told

      def index = JSON.parse(File.read(Dir[File.join(@home, "projects/*/index.json")][0]))

      def test_the_next_session_is_told_the_shape_of_what_there_is
        say(BIG)
        say("$last = rows.last(100); few = [1]; nil")
        assert_equal %w[$last rows], index["shapes"].map { _1["name"] }
        assert_match(/\A\[{"id" => Integer 2900\.\.2999/, index["shapes"][0]["text"])
        kept = index["shapes"]
        reopen
        value("1")
        assert_equal kept, index["shapes"]
        value("$last.each { _1['new'] = 1.5 }; 1")
        assert_includes index["shapes"][0]["text"], '"new" => Float 1.5'
        value("$last = nil; 1")
        assert_equal %w[rows], index["shapes"].map { _1["name"] }
      end

      def test_alternating_data_is_not_taken_for_all_the_same
        assert_match(/"svc" => "a"\/"b"}/, say("r = Array.new(6000) { |i| { 'svc' => %w[a b][i % 2] } }; nil"))
      end

      # ---- .rws

      def know(text, name = "logs.rb")
        FileUtils.mkdir_p(File.join(@project, ".rws"))
        File.write(File.join(@project, ".rws", name), text)
      end

      def test_a_method_of_a_file_that_changed_is_the_new_one
        know("def answer = 1\n")
        assert_equal "1", value("load PROJECT.join('.rws/logs.rb').to_s; def mine = answer; answer")
        reopen
        assert_equal "[1, 1]", value("[answer, mine]")
        know("# Now two.\n\ndef answer = 2\n")
        reopen
        assert_equal "[2, 2]", value("[answer, mine]")
      end

      # Whatever plain data turns make and change, a new guest has what the old one had, shared in the same way.
      def test_random_sessions_survive_restarts
        random = Random.new(11)
        say("a = Array.new(2500) { |i| [i, { 'k' => i.to_s }] }\nb = a.first(3)\nc = {}\n@d = [1]\nnil")
        steps = ["a[%d][1]['k'] << 'x'", "b = a.last(%d + 1)", "c[%d] = a[%d]", "a = a.reverse", "@d = a.map { _1[1] }", "@d << %d",
                 "a[%d] = [%d]", "c = a.to_h { [_1[0], _1] }", "b << c.values.first", "a = Array.new(2500) { |i| [i, { 'k' => 'n' }] }", "c = {}"]
        state = "[a, b, c, @d].then { |all| seen = {}.compare_by_identity; [all.hash, all.map { |v| (v.is_a?(Hash) ? v.values : v).map { |x| seen[x] ||= seen.size } }.hash] }"
        25.times do
          say(format(steps.sample(random: random).gsub("%d") { random.rand(200).to_s }) + "; nil")
          assert_equal "ok", @last.status
          next unless random.rand(2).zero?

          before = value("#{state.sub('all.hash', 'Marshal.dump(all.map(&:to_a)).sum')}")
          reopen
          assert_equal before, value("#{state.sub('all.hash', 'Marshal.dump(all.map(&:to_a)).sum')}")
        end
      end
    end
  end
end
