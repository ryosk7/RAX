# frozen_string_literal: true

require "test_helper"
require "support/fake_http_server"
require "rax/provider/anthropic"

module Rax
  # Contract tests of the Anthropic adapter (design §13 S2 criterion 2)
  # against the stream fixtures in test/fixtures/anthropic (see its README:
  # written from the documented format, not recorded).
  class AnthropicTest < Minitest::Test
    FIXTURES = File.expand_path("../fixtures/anthropic", __dir__)
    API_KEY = "sk-test-0123456789"

    def fixture(name)
      File.binread(File.join(FIXTURES, "#{name}.sse"))
    end

    def request(messages: [{ "role" => "user", "content" => [{ "type" => "text", "text" => "hi" }] }], **extra)
      LLMRequest.new(model: "claude-opus-5-5", system_blocks: [{ "type" => "text", "text" => "conventions" }],
                     tools: [{ "name" => "run_ruby", "input_schema" => { "type" => "object" } }],
                     messages: messages, max_output_tokens: 4096, **extra)
    end

    def complete(*script, chunked: 7, on_event: nil)
      script = script.map do |entry|
        entry.is_a?(String) ? { status: 200, chunks: fixture(entry).b.scan(/.{1,#{chunked}}/mn) } : entry
      end
      server = FakeHTTPServer.new(script)
      provider = Provider::Anthropic.new(api_key: -> { API_KEY }, url: server.url)
      [provider.complete(request: request, on_event: on_event), server]
    ensure
      server&.close
    end

    def error_of(*script)
      complete(*script)
      flunk "expected a ProviderError"
    rescue ProviderError => e
      e
    end

    def test_parallel_tool_use
      completion, server = complete("parallel_tool_use")
      native = completion.native
      assert_equal "tool_use", native["stop_reason"]
      assert_equal %w[text tool_use tool_use], native["content"].map { |b| b["type"] }
      assert_equal "Two lookups at once \u2014 ok.", native["content"][0]["text"]
      response = Provider::Anthropic.new(api_key: -> { "" }).response(native, raw_ref: "r")
      assert_equal [{ "id" => "toolu_01A", "name" => "run_ruby", "input" => { "code" => "items = notes.list\nitems.size" } },
                    { "id" => "toolu_01B", "name" => "run_ruby", "input" => { "code" => "1.5e3 + 0.1" } }],
                   response.tool_calls
      assert_equal({ "input" => 812, "cache_read" => 0, "cache_write" => 800, "output" => 89 }, response.usage)
      assert_equal "msg_01Par", response.response_id
      headers = server.requests[0].headers
      assert_equal API_KEY, headers["x-api-key"]
      assert_equal Provider::Anthropic::API_VERSION, headers["anthropic-version"]
      assert_equal "/v1/messages", server.requests[0].path
    end

    # Thinking blocks come back exactly as streamed: text, signature and the
    # whole redacted block (design §4.3.1).
    def test_thinking_blocks_are_kept_unchanged
      completion, = complete("thinking")
      blocks = completion.native["content"]
      assert_equal({ "type" => "thinking", "thinking" => "The list has 4 items; I should keep the first.\n",
                     "signature" => "EqQBCgIYAhIM1gbcDa9GJwZA2b3hGgxBdjrkzLoky3dl1pkiMOYds+/==" }, blocks[0])
      assert_equal({ "type" => "redacted_thinking",
                     "data" => "EmwKAhgBEgy3va3pzix/LafPsn4aDFIT2Xlxh0L5L8rLVyIwxtE3rAFBa8cr3qpPkNRj2YfWXGmKDxH4mPnZ5sQ7vB5URj2pmCo6CC5j0Xg=" },
                   blocks[1])
    end

    # The truncated last tool_use keeps the empty input it opened with; the
    # loop runs none of a max_tokens response's tool uses (design §4.3.2).
    def test_max_tokens_cut
      completion, = complete("max_tokens")
      native = completion.native
      assert_equal "max_tokens", native["stop_reason"]
      assert_equal({ "code" => "x = 1" }, native["content"][0]["input"])
      assert_equal({}, native["content"][1]["input"])
    end

    def test_refusal_keeps_stop_details
      completion, = complete("refusal")
      response = Provider::Anthropic.new(api_key: -> { "" }).response(completion.native, raw_ref: "r")
      assert_equal "refusal", response.stop_reason
      assert_equal "cyber", response.stop_details["category"]
    end

    def test_rate_limited_with_retry_after
      error = error_of({ status: 429, headers: { "retry-after" => "7" },
                         body: '{"type":"error","error":{"type":"rate_limit_error","message":"slow down"}}' })
      assert_equal :rate_limited, error.kind
      assert_equal 7.0, error.retry_after
      assert_equal 429, error.status
    end

    def test_spend_cap_is_not_retryable
      error = error_of({ status: 429, body: '{"type":"error","error":{"type":"rate_limit_error","message":"cap",' \
                                            '"details":{"error_code":"enforced_spend_limit_reached"}}}' })
      assert_equal :invalid, error.kind
    end

    def test_overloaded_by_status_and_mid_stream
      assert_equal :overloaded, error_of({ status: 529, body: '{"type":"error","error":{"type":"overloaded_error"}}' }).kind
      assert_equal :overloaded, error_of("overloaded_midstream").kind
    end

    def test_a_stream_cut_mid_way_is_transient
      assert_equal :transient, error_of("cut").kind
      provider = Provider::Anthropic.new(api_key: -> { "" })
      server = FakeHTTPServer.new([{ cut: true, chunks: [fixture("cut")] }])
      error = assert_raises(TransportError) do
        Provider::Anthropic.new(api_key: -> { "" }, url: server.url).complete(request: request)
      end
      assert_equal :transient, provider.classify_error(error)
    ensure
      server&.close
    end

    def test_error_classification_by_status
      { 400 => :invalid, 404 => :invalid, 413 => :invalid, 301 => :invalid, 401 => :auth, 403 => :auth,
        500 => :transient, 504 => :transient, 408 => :transient }.each do |status, kind|
        assert_equal kind, error_of({ status: status, body: "not json" }).kind, "status #{status}"
      end
      assert_equal :overloaded, error_of({ status: 503, body: '{"error":{"type":"overloaded_error"}}' }).kind
      assert_equal :invalid, error_of({ status: 500, headers: { "x-should-retry" => "false" }, body: "" }).kind
    end

    def test_malformed_streams_are_invalid
      { "delta before start" => "event: x\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"a\"}}\n\n",
        "not json" => "data: {nope\n\n",
        "stop without start" => "data: {\"type\":\"message_stop\"}\n\n",
        "block never stopped" => fixture("cut") + "data: {\"type\":\"message_stop\"}\n\n",
        "unknown delta" => fixture("cut").sub("text_delta", "mystery_delta") }.each do |what, body|
        assert_equal :invalid, error_of({ status: 200, chunks: [body] }).kind, what
      end
    end

    # A response without any delta still has a time to first token.
    def test_ttft_without_deltas
      body = fixture("thinking").split("\n\n").reject { |e| e.include?("_delta\"") }.join("\n\n") + "\n\n"
      completion, = complete({ status: 200, chunks: [body] })
      assert_kind_of Integer, completion.ttft_ms
      assert_equal "redacted_thinking", completion.native["content"][1]["type"]
    end

    def test_on_event_sees_every_event_and_ttft_is_measured
      seen = []
      completion, = complete("end_turn", on_event: ->(event) { seen << event["type"] })
      assert_equal %w[message_start content_block_start content_block_delta content_block_stop message_delta message_stop], seen
      assert_kind_of Integer, completion.ttft_ms
    end

    # Markers go on the last system block and the last block of the last
    # message, only in the bytes sent (design §4.3.1, §4.4).
    def test_serialize_places_breakpoints_by_position
      messages = [{ "role" => "user", "content" => [{ "type" => "text", "text" => "a" }, { "type" => "text", "text" => "b" }] }]
      req = request(messages: messages, cache_breakpoints: %i[system last_message], options: { "temperature" => 0 })
      provider = Provider::Anthropic.new(api_key: -> { "" })
      body = JSON.parse(provider.serialize(req))
      assert_equal({ "type" => "ephemeral" }, body["system"][0]["cache_control"])
      assert_nil body["messages"][0]["content"][0]["cache_control"]
      assert_equal({ "type" => "ephemeral" }, body["messages"][0]["content"][1]["cache_control"])
      assert_equal true, body["stream"]
      assert_equal 0, body["temperature"]
      refute messages[0]["content"][1].key?("cache_control"), "the record must not change"
      assert_equal provider.serialize(req), provider.serialize(req)
      marked = [{ "role" => "user", "content" => [{ "type" => "text", "text" => "a", "cache_control" => { "type" => "ephemeral" } }] }]
      assert_raises(ArgumentError) { provider.serialize(request(messages: marked, cache_breakpoints: [:last_message])) }
      assert_raises(ArgumentError) { provider.serialize(request(options: { "stream" => false })) }
    end
  end
end
