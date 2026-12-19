# frozen_string_literal: true

require "test_helper"
require "support/guest_helper"
require "rax/loop"
require "rax/model/claude_code"

module Rax
  # The claude -p model adapter (D-0019) against a fake claude that speaks stream-json, driving a real guest.
  class ClaudeCodeModelTest < Minitest::Test
    include GuestHelper

    FAKE = File.expand_path("../support/fake_claude.rb", __dir__)

    def setup
      make_dirs
      @session = Session.new(project: @project, home: File.join(@root, "home"), limits: test_limits)
      @log = File.join(@root, "fake.log")
      @bin = File.join(@root, "claude")
      File.write(@bin, "#!/bin/sh\nexec #{RbConfig.ruby} #{FAKE} \"$@\"\n")
      File.chmod(0o700, @bin)
    end

    def teardown
      @model&.close
      @session.close
      remove_dirs
    end

    def model(replies)
      ENV["FAKE_CLAUDE_REPLIES"] = JSON.generate(replies)
      ENV["FAKE_CLAUDE_LOG"] = @log
      @model = Model::ClaudeCode.new(model: "test-model", bin: @bin, timeout_s: 30)
    end

    def test_the_loop_runs_through_one_process_sending_only_new_messages
      m = model(["```ruby\nx = 6 * 7\n```", "```ruby\nx + 1\n```", "The answer is 43."])
      result = Loop.new(session: @session, model: m).run("Compute something.")
      assert_equal "finished", result.stop
      assert_equal "The answer is 43.", result.answer
      assert_equal 3, result.model_calls
      assert_equal({ "input" => 1809, "cached_input" => 1500, "output" => 60 }, result.usage)
      assert_in_delta 0.03, m.cost_usd
      lines = File.readlines(@log).map { JSON.parse(_1) }
      assert_equal Loop::SYSTEM, lines[0]["system"]
      refute_equal File.realpath(@project), File.realpath(lines[0]["cwd"]), "claude runs in an empty directory"
      sent = lines.drop(1).map { _1.dig("message", "content") }
      assert_equal 3, sent.size, "one process, one line per call"
      assert_equal "Compute something.", sent[0]
      assert_match(/\Aturn 1 ok .*=> 42 \(Integer\)/m, sent[1])
      assert_match(/=> 43 \(Integer\)/, sent[2])
    ensure
      ENV.delete("FAKE_CLAUDE_REPLIES")
      ENV.delete("FAKE_CLAUDE_LOG")
    end

    def test_a_request_that_does_not_continue_the_conversation_is_refused
      m = model(["one", "two"])
      first = ModelRequest.new(system: "s", messages: [{ "role" => "user", "content" => "a" }], max_output_tokens: 10)
      assert_equal "one", m.complete(first).text
      forked = ModelRequest.new(system: "s", messages: [{ "role" => "user", "content" => "b" }], max_output_tokens: 10)
      error = assert_raises(ModelError) { m.complete(forked) }
      assert_equal :invalid, error.kind
    ensure
      ENV.delete("FAKE_CLAUDE_REPLIES")
      ENV.delete("FAKE_CLAUDE_LOG")
    end

    def test_a_claude_that_exits_is_a_model_error
      m = model([])
      request = ModelRequest.new(system: "s", messages: [{ "role" => "user", "content" => "a" }], max_output_tokens: 10)
      error = assert_raises(ModelError) { m.complete(request) }
      assert_equal :transient, error.kind
    ensure
      ENV.delete("FAKE_CLAUDE_REPLIES")
      ENV.delete("FAKE_CLAUDE_LOG")
    end
  end
end
