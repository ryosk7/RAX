# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "support/fake_http_server"
require "rax/conversation"
require "rax/provider/anthropic"
require "rax/session_keys"

module Rax
  # core/S2 acceptance (design §13): (1) the conversation rebuilt from the
  # journal is byte-identical to the one recorded in each request, and the
  # breakpoint markers re-applied reproduce the request bytes sent; (3)
  # against a server returning retryable errors, HTTP requests = llm_request
  # records.
  class ConversationTest < Minitest::Test
    FIXTURES = File.expand_path("../fixtures/anthropic", __dir__)
    KEYS = SessionKeys.generate
    API_KEY = "sk-test-never-journaled-4242"
    SYSTEM = [{ "type" => "text", "text" => "conventions" }, { "type" => "text", "text" => "index" }].freeze
    TOOLS = [{ "name" => "run_ruby", "input_schema" => { "type" => "object" } },
             { "name" => "finish", "input_schema" => { "type" => "object" } }].freeze

    def stream(name)
      { status: 200, chunks: File.binread(File.join(FIXTURES, "#{name}.sse")).b.scan(/.{1,13}/mn) }
    end

    def request_for(messages)
      LLMRequest.new(model: "claude-opus-5-5", system_blocks: SYSTEM, tools: TOOLS, messages: messages,
                     cache_breakpoints: %i[system last_message], max_output_tokens: 8192)
    end

    def session(script, **options)
      Dir.mktmpdir do |root|
        server = FakeHTTPServer.new(script)
        journal = Journal.open(File.join(root, "s1"), sid: "s1", epoch: "ep_1", keys: KEYS)
        provider = Provider::Anthropic.new(api_key: -> { API_KEY }, url: server.url)
        sleeps = []
        conversation = Conversation.new(journal: journal, provider: provider, sleep: ->(s) { sleeps << s }, **options)
        yield conversation, journal, server, provider, sleeps, root
      ensure
        journal&.close
        server&.close
      end
    end

    def strip_markers(messages)
      messages.map do |message|
        message.merge("content" => message["content"].map { |block| block.except("cache_control") })
      end
    end

    def test_rebuilt_conversation_and_request_bytes_are_identical
      script = [{ status: 429, headers: { "retry-after" => "3" }, body: '{"type":"error","error":{"type":"rate_limit_error"}}' },
                stream("parallel_tool_use"),
                stream("overloaded_midstream"),
                stream("thinking"),
                stream("cut"),
                stream("end_turn"),
                stream("refusal")]
      session(script) do |conversation, journal, server, provider, sleeps, root|
        conversation.user_message("List my notes and count them.")
        responses = []
        4.times do
          response = conversation.call(request_for(conversation.messages))
          responses << response
          response.tool_calls.each do |call|
            conversation.observation(tool_use_id: call["id"], content: "<turn n=\"1\" status=\"ok\">#{call["id"]} &lt;ok&gt;</turn>")
          end
          conversation.user_message("Thanks. Next: \u65e5\u672c\u8a9e.") if response.stop_reason == "end_turn"
        end

        requests = journal.records.select { |r| r["t"] == "llm_request" }
        # (3) one llm_request record per HTTP request, retries included.
        assert_equal 7, server.requests.length
        assert_equal server.requests.length, requests.length
        assert_equal [1, 2, 1, 2, 1, 2, 1], requests.map { |r| r["attempt"] }
        assert_equal [3.0, 1.0, 1.0], sleeps

        requests.each_with_index do |record, index|
          sent = server.requests[index].body.b
          assert_equal sent, journal.blobs.get(record["request_ref"]), "request #{index} stored unchanged"
          rebuilt = conversation.messages(through: record["n"])
          # (1) the markers re-applied to the rebuilt record give the bytes sent ...
          assert_equal sent, provider.serialize(request_for(rebuilt)).b, "request #{index} bytes"
          # ... and the record is the sent conversation without its markers.
          assert_equal CanonicalJSON.generate(strip_markers(JSON.parse(sent)["messages"])),
                       CanonicalJSON.generate(rebuilt), "request #{index} conversation"
        end

        # Each response's blocks, as the adapter assembled them in memory, are
        # the assistant message the journal rebuilds (nothing lost or changed;
        # compared in canonical form, which is JSON equality).
        assistant = conversation.messages.select { |m| m["role"] == "assistant" }
        assert_equal responses.map { |r| CanonicalJSON.generate(r.content) },
                     assistant.map { |m| CanonicalJSON.generate(m["content"]) }

        last = JSON.parse(server.requests.last.body)["messages"]
        assert_equal %w[user assistant user assistant user assistant user], last.map { |m| m["role"] }
        # The results of one response go back in one user message.
        assert_equal %w[tool_result tool_result], last[2]["content"].map { |b| b["type"] }
        assert_equal %w[toolu_01A toolu_01B], last[2]["content"].map { |b| b["tool_use_id"] }
        # Thinking blocks are returned exactly as received.
        assert_equal "EqQBCgIYAhIM1gbcDa9GJwZA2b3hGgxBdjrkzLoky3dl1pkiMOYds+/==", last[3]["content"][0]["signature"]
        assert_equal "redacted_thinking", last[3]["content"][1]["type"]

        # The API key never reaches the journal or a blob.
        Dir.glob(File.join(root, "**", "*")).select { |f| File.file?(f) }.each do |file|
          refute_includes File.binread(file), API_KEY, file
        end
        response = journal.records.select { |r| r["t"] == "llm_response" }.last
        assert_equal "refusal", response["stop_reason"]
      end
    end

    def test_retries_run_out
      error = { status: 529, body: '{"type":"error","error":{"type":"overloaded_error"}}' }
      session([error, error, error], max_attempts: 3, base_delay: 0.5) do |conversation, journal, server, _, sleeps|
        conversation.user_message("hi")
        assert_raises(LLMUnavailable) { conversation.call(request_for(conversation.messages)) }
        assert_equal 3, server.requests.length
        assert_equal 3, journal.records.count { |r| r["t"] == "llm_request" }
        assert_equal [0.5, 1.0], sleeps
        assert_equal 0, journal.records.count { |r| r["t"] == "llm_response" }
      end
    end

    def test_invalid_and_auth_are_not_retried
      [[400, :invalid], [401, :auth]].each do |status, kind|
        session([{ status: status, body: "{}" }]) do |conversation, journal, server|
          conversation.user_message("hi")
          error = assert_raises(ProviderError) { conversation.call(request_for(conversation.messages)) }
          assert_equal kind, error.kind
          assert_equal 1, server.requests.length
          assert_equal 1, journal.records.count { |r| r["t"] == "llm_request" }
        end
      end
    end

    # The llm_request record is durable before any byte is sent: a server
    # that sees the request can already find it in the journal.
    def test_the_request_is_journaled_before_it_is_sent
      session([stream("end_turn")]) do |conversation, journal|
        conversation.user_message("hi")
        seen = nil
        conversation.call(request_for(conversation.messages), on_event: lambda { |_|
          seen ||= journal.records.map { |r| r["t"] }
        })
        assert_equal %w[user_message llm_request], seen
      end
    end
  end
end
