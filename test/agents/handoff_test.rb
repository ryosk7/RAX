# frozen_string_literal: true

require "test_helper"
require "json"
require "stringio"
require "tmpdir"
require "rws/agent/handoff"

module RWS
  module Agent
    # `rws hook user-prompt-submit` (docs/design/ruby-behind.md 27-31): at a large context it asks for the turn in a
    # subagent; otherwise it prints nothing, and it never fails the agent's session.
    class HandoffTest < Minitest::Test
      def transcript(dir, *usages)
        path = File.join(dir, "t.jsonl")
        File.write(path, usages.map { |u| JSON.generate("type" => "assistant", "message" => { "usage" => u }) + "\n" }.join +
                         "{\"type\":\"user\",\"message\":{\"content\":\"hi\"}}\n")
        path
      end

      def run_hook(input, env = {})
        out = StringIO.new
        assert_equal 0, Handoff.user_prompt_submit(stdin: StringIO.new(input), stdout: out, env: { "RWS_HOME" => @home }.merge(env))
        out.string
      end

      def setup = @home = Dir.mktmpdir
      def teardown = FileUtils.rm_rf(@home)

      def test_a_large_context_asks_for_a_subagent
        path = transcript(@home, { "input_tokens" => 5 }, { "input_tokens" => 2, "cache_creation_input_tokens" => 1_000,
                                                            "cache_read_input_tokens" => 120_000 })
        out = JSON.parse(run_hook(JSON.generate("transcript_path" => path)))
        assert_equal "UserPromptSubmit", out.dig("hookSpecificOutput", "hookEventName")
        assert_includes out.dig("hookSpecificOutput", "additionalContext"), "context is 121k tokens"
        assert_includes out.dig("hookSpecificOutput", "additionalContext"), "subagent"
      end

      def test_a_small_context_adds_nothing
        path = transcript(@home, { "input_tokens" => 2, "cache_read_input_tokens" => 99_000 })
        assert_equal "", run_hook(JSON.generate("transcript_path" => path))
      end

      def test_the_limit_can_be_set
        path = transcript(@home, { "input_tokens" => 2, "cache_read_input_tokens" => 50_000 })
        refute_empty run_hook(JSON.generate("transcript_path" => path), "RWS_HANDOFF_LIMIT" => "40000")
        assert_equal "", run_hook(JSON.generate("transcript_path" => path), "RWS_HANDOFF_LIMIT" => "x")
      end

      def test_bad_input_never_fails
        assert_equal "", run_hook("not json")
        assert_equal "", run_hook(JSON.generate("transcript_path" => File.join(@home, "missing.jsonl")))
        assert_equal "", run_hook(JSON.generate("transcript_path" => @home))
        File.write(File.join(@home, "bad.jsonl"), "{\"usage\": 1, broken\n")
        assert_equal "", run_hook(JSON.generate("transcript_path" => File.join(@home, "bad.jsonl")))
      end
    end
  end
end
