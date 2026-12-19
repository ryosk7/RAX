# frozen_string_literal: true

require "test_helper"
require "support/guest_helper"
require "rax/loop"

module Rax
  # RAX's own loop (design C8) with a scripted model over a real guest.
  class LoopTest < Minitest::Test
    include GuestHelper

    def setup
      make_dirs
      @session = Session.new(project: @project, home: File.join(@root, "home"), limits: test_limits)
    end

    def teardown
      @session.close
      remove_dirs
    end

    def test_code_blocks_become_turns_and_a_reply_without_code_is_the_answer
      model = Model::Scripted.new([
        "Let me look.\n```ruby\nwords = File.read('a.txt').split\nwords.size\n```",
        "```ruby\nwords.first.upcase\n```",
        "The word is HELLO.",
      ])
      result = Loop.new(session: @session, model: model).run("What is the word in a.txt?")
      assert_equal "finished", result.stop
      assert_equal "The word is HELLO.", result.answer
      assert_equal 3, result.model_calls
      assert_equal %w[ok ok], result.turns
      second = model.requests[1].messages
      assert_equal "user", second.last["role"]
      assert_match(/\Aturn 1 ok in [\d.]+ ms\n=> 1 \(Integer\)/, second.last["content"])
      assert_match(/=> "HELLO"/, model.requests[2].messages.last["content"])
    end

    # Knowledge written to .rax by one session is loaded by the next (D-0021); the rest of the project stays read-only.
    def test_knowledge_in_rax_reaches_the_next_session
      model = Model::Scripted.new([
        "```ruby\nw = begin; File.write('a.txt', 'x'); rescue SystemCallError => e; e.class; end\n" \
        "File.write('.rax/words.rb', \"def shout(s) = s.upcase + '!'\\n\")\nw\n```",
        "Kept.",
      ])
      Loop.new(session: @session, model: model).run("Keep a helper.")
      assert_match(/=> Errno::E(ROFS|ACCES|PERM)/, model.requests[1].messages.last["content"])
      assert_equal "hello\n", File.read(File.join(@project, "a.txt"))
      assert_equal "def shout(s) = s.upcase + '!'\n", File.read(File.join(@project, ".rax/words.rb"))
      @session.close
      @session = Session.new(project: @project, home: File.join(@root, "home2"), limits: test_limits)
      reply = @session.run("shout('hi')")
      assert_match(/\Aloaded .rax: words.rb\nturn 1 ok .*\n=> "HI!"/m, reply.text)
    end

    def test_several_blocks_in_one_reply_are_one_turn
      assert_equal "a = 1\nb = 2", Loop.code_of("x\n```ruby\na = 1\n```\ntext\n```ruby\nb = 2\n```")
      assert_nil Loop.code_of("no code here\n```python\nprint(1)\n```")
    end

    def test_the_budget_ends_the_run
      model = Model::Scripted.new(Array.new(3) { "```ruby\n1\n```" })
      result = Loop.new(session: @session, model: model, max_calls: 3).run("loop")
      assert_equal "budget", result.stop
      assert_equal 3, result.model_calls
    end

    def test_a_model_error_ends_the_run
      model = Model::Scripted.new([ModelError.new("down", kind: :transient)])
      result = Loop.new(session: @session, model: model).run("x")
      assert_equal "model_error", result.stop
    end
  end
end
