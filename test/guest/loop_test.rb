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
