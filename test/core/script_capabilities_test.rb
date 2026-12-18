# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "rax/script"
require "rax/journal"

module Rax
  # core/S6: capabilities, output, finish! and concurrently.
  class ScriptCapabilitiesTest < Minitest::Test
    KEYS = SessionKeys.generate
    CLOCK = -> { Time.utc(2026, 12, 18, 1, 2, 3) }
    P = Effects::Param

    def setup
      @dir = Dir.mktmpdir
      @journal = Journal.open(@dir, sid: "s1", keys: KEYS, clock: CLOCK)
      @calls = Thread::Queue.new
      @latency = ->(_method) { 0 }
      adapter = lambda do |method, args|
        sleep(@latency.call(method))
        @calls << [method, args]
        case method
        when "get" then "page #{args[0]}"
        when "search" then args[0].upcase
        when "write" then args[0].length
        when "odd" then Object.new
        end
      end
      @tool = Effects::Tool.new(
        target: "tool:web",
        specs: {
          "get" => Effects::MethodSpec.new(effect_class: :read, params: [P.new(name: "id", type: :integer)],
                                           doc: "fetch a page"),
          "search" => Effects::MethodSpec.new(effect_class: :read,
                                              params: [P.new(name: "query", type: :string),
                                                       P.new(name: "limit", type: :integer, required: false,
                                                             keyword: true)]),
          "write" => Effects::MethodSpec.new(effect_class: :outward, params: [P.new(name: "text", type: :string)]),
          "odd" => Effects::MethodSpec.new(effect_class: :outward, arity: 0..0),
        },
        adapter: adapter,
      )
      @tools = [@tool, Effects.clock_tool(CLOCK)]
    end

    def teardown
      @journal.close
      FileUtils.remove_entry(@dir)
    end

    def run_task(source, locals: {}, limits: Script::Limits.new, journal: @journal, replay: nil)
      handler = Effects::Handler.new(keys: KEYS, tools: @tools, journal: journal, replay: replay,
                                     approver: ->(_e, _m) { :allow })
      handler.run(turn: 1, attempt: 1) { Script.run(source, locals: locals, limits: limits, tools: @tools) }
    end

    def ok(source, **options)
      outcome = run_task(source, **options)
      assert_equal :ok, outcome.status, outcome.error
      outcome
    end

    def error(source, **options)
      outcome = run_task(source, **options)
      refute_equal :ok, outcome.status, "expected an error from #{source}"
      outcome.error
    end

    def types
      @journal.records.map { |r| r["t"] }
    end

    def test_a_capability_call_is_an_effect
      outcome = ok("web.get(3)")
      assert_equal "page 3", outcome.value
      assert_equal 1, outcome.effects
      assert_equal %w[decision effect_intent effect_result], types
      assert_equal "tool:web", @journal.records[1]["target"]
    end

    def test_caps_help_and_the_cap_value
      assert_equal %w[clock web], ok("caps").value
      help = ok("help(web)").value
      assert_includes help, "web.get(id (Integer)) -> read  # fetch a page"
      assert_includes help, "web.search(query (String), limit: Integer?) -> read"
      assert_equal "#<Cap web>", ok("web.inspect").value
      assert_equal "#<Cap web>", ok('"#{web}"').value
      assert_equal 1, ok("w = web; w.get(1).length - 5").value
      assert_includes error("help(1)"), "help takes a capability"
    end

    def test_unknown_methods_suggest_the_manifest
      message = error("web.gett(1)")
      assert_includes message, "undefined method 'gett' for capability web (NoMethodError)"
      assert_includes message, "Did you mean?  get"
      assert_empty types
    end

    # Acceptance 2: an argument outside the schema is an error without an
    # intent.
    def test_schema_violations_are_errors_without_an_intent
      assert_includes error('web.get("1")'), "web.get: id must be an Integer (Rax::EffectError)"
      assert_includes error("web.get"), "wrong number of arguments"
      assert_includes error('web.search("a", limit: "x")'), "limit: must be an Integer"
      assert_includes error('web.search("a", lmit: 1)'), "unknown keyword :lmit"
      assert_includes error("web.write(1)"), "text must be a String"
      assert_empty types
      assert_equal "A", ok('web.search("a", limit: 1)').value
      assert_equal "B", ok('web.search("b")').value
    end

    def test_effect_errors_can_be_rescued_by_the_snippet
      value = ok('begin; web.get("x"); rescue Rax::EffectError => e; "caught"; end').value
      assert_equal "caught", value
    end

    def test_outward_result_that_is_not_a_value_needs_attention
      assert_raises(NeedsAttention) { run_task("web.odd") }
      result = @journal.records.find { |r| r["t"] == "effect_result" }
      assert_equal "unknown", result["status"]
      assert_includes types, "needs_attention"
    end

    def test_puts_print_and_p_write_the_output
      outcome = ok('puts "a", [1, [2, nil]]; print "x", 1; p :s, "q"; puts; puts []; 5')
      assert_equal "a\n1\n2\n\nx1:s\n\"q\"\n\n\n", outcome.output
      assert_equal 5, outcome.value
      assert_equal [1, 2], ok("p 1, 2").value
      assert_equal 1, ok("p 1").value
    end

    def test_output_is_cut_at_its_cap
      outcome = ok('20.times { puts "x" * 10 }', limits: Script::Limits.new(max_output_bytes: 50))
      assert_equal 50, outcome.output.bytesize
      assert outcome.output_truncated
    end

    def test_finish_ends_the_snippet_with_an_answer
      outcome = ok('x = 1; finish!("done #{x}"); x = 2')
      assert outcome.finished
      assert_equal "done 1", outcome.value
      outcome = ok("[1, 2].each { |i| finish!(i) if i == 1 }; 3")
      assert_equal [true, 1], [outcome.finished, outcome.value]
      refute ok("1").finished
      assert_includes error("finish!(1, 2)"), "wrong number of arguments"
    end

    # Acceptance 1: two tools called concurrently are one batch, journaled
    # in a fixed order whatever the adapters' latencies.
    def test_concurrently_journals_one_batch_in_a_fixed_order
      orders = 5.times.map do |i|
        rng = Random.new(i)
        @latency = ->(_m) { rng.rand * 0.02 }
        journal_dir = Dir.mktmpdir
        journal = Journal.open(journal_dir, sid: "s#{i}", keys: KEYS, clock: CLOCK)
        outcome = ok('concurrently { a = 1; [web.get(a), web.search("q"), clock.now, web.get(2)] }',
                     journal: journal)
        assert_equal ["page 1", "Q", "2026-12-18T01:02:03.000Z", "page 2"], outcome.value
        records = journal.records.map { |r| [r["t"], r["seq"], r["path"]] }
        journal.close
        FileUtils.remove_entry(journal_dir)
        records
      end
      assert_equal 1, orders.uniq.length
      results = orders[0].select { |t, _, _| t == "effect_result" }
      assert_equal [[1, [0]], [2, [1]], [3, [2]], [4, [3]]], results.map { |_, seq, path| [seq, path] }
      decisions = orders[0].each_index.select { |i| orders[0][i][0] == "decision" }
      assert decisions.last < orders[0].index { |t, _, _| t == "effect_result" }, "all prepared before any result"
    end

    def test_concurrently_children_with_several_effects
      outcome = ok("concurrently { [web.get(1) + web.get(2), 7, web.get(3)] }")
      assert_equal ["page 1page 2", 7, "page 3"], outcome.value
      seqs = @journal.records.select { |r| r["t"] == "effect_result" }.map { |r| [r["seq"], r["path"]] }
      assert_equal [[1, [0]], [2, [2]], [3, [0]]], seqs
    end

    def test_concurrently_replays
      ok("concurrently { [web.get(1), clock.now] }")
      records = @journal.records
      recording = Effects::Recording.from_journal(records, @journal.blobs, turn: 1, attempt: 1)
      replayed = run_task("concurrently { [web.get(1), clock.now] }", journal: nil, replay: recording)
      assert_equal ["page 1", "2026-12-18T01:02:03.000Z"], replayed.value
    end

    def test_concurrently_rules
      assert_includes error("concurrently { |x| [1] }"), "ends in an Array literal"
      assert_includes error("concurrently { 1 }"), "ends in an Array literal"
      assert_includes error("concurrently { [concurrently { [1] }] }"), "cannot be nested"
      assert_equal [nil], ok("concurrently { x = 1; [nil] }").value
      assert_includes error("concurrently { x = 1; [x] }; x"), "undefined local variable or method 'x'"
    end

    def test_errors_in_a_child_reach_the_snippet
      value = ok('begin; concurrently { [web.get(1), web.get("x")] }; rescue Rax::EffectError => e; e.message; end')
        .value
      assert_includes value, "id must be an Integer"
    end

    # The escape corpus for capabilities (design 4.5, acceptance 3).
    def test_capability_tricks_are_refused
      [
        "web.send(:get, 1)", "web.public_send(:get, 1)", "web.method(:get)", "web.instance_variable_get(:@x)",
        "web.adapter", "web.target", "web.tool", 'web.get(1) { |x| x }', "web.class", "web.dup",
        "Rax.perform(1)", "Fiber.yield(1)", "web.get(*[1])", "web.get(**{})",
        "concurrently { [Fiber.yield(1)] }", "x = caps; x[0].get(1)", 'help("web").get',
        "Cap.new(name: 'web', target: 'tool:other')", "Rax::Script::Cap",
      ].each do |source|
        outcome = run_task(source)
        refute_equal :ok, outcome.status, "#{source} should be refused"
        assert_operator outcome.effects, :<=, 0, source
      end
      assert_empty types
    end

    def test_a_cap_is_not_a_hash_key
      assert_includes error("h = {web => 1}"), "a Hash key must be"
      assert_equal [true, false], ok("[web == web, web == clock]").value
    end

    def test_effects_are_budgeted
      message = error("10.times { |i| web.get(i) }", limits: Script::Limits.new(max_effects: 3))
      assert_includes message, "effects per turn"
    end

    def test_a_capability_outside_a_task_is_an_internal_error
      outcome = Script.run("web.get(1)", tools: @tools)
      assert_equal :internal, outcome.status
    end
  end
end
