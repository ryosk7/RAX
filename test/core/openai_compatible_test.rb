# frozen_string_literal: true

require "test_helper"
require "support/fake_http_server"
require "rax/model"

module Rax
  # core/S8 acceptance 3: the adapter against streams recorded from a local
  # server (test/fixtures/openai_compatible), served from 127.0.0.1.
  class OpenAICompatibleTest < Minitest::Test
    FIXTURES = File.expand_path("../fixtures/openai_compatible", __dir__)

    def fixture(name)
      File.binread(File.join(FIXTURES, name))
    end

    def request(**options)
      ModelRequest.new(system: "sys", messages: [{ "role" => "user", "content" => "hi" }], max_output_tokens: 50,
                       stop: [], options: options)
    end

    # Splits bytes into uneven chunks, so events cross chunk boundaries.
    def chunks(bytes)
      sizes = [1, 7, 64, 3, 500]
      out = []
      until bytes.empty?
        size = sizes[out.length % sizes.length]
        out << bytes.byteslice(0, size)
        bytes = bytes.byteslice(size, bytes.bytesize) || "".b
      end
      out
    end

    def complete(*script, token: nil, **options)
      server = FakeHTTPServer.new(script)
      model = Model::OpenAICompatible.new(base_url: server.url("/v1"), model: "m", token: token)
      [model.complete(request(**options)), server.requests]
    ensure
      server&.close
    end

    def test_a_recorded_stream_becomes_a_response
      response, requests = complete({ status: 200, chunks: chunks(fixture("ok.sse")) })
      assert_equal "stop", response.finish_reason
      assert_match(/\A```ruby\n.*finish!\(sum\)\n```\z/m, response.text)
      assert_equal({ "input" => 43, "cached_input" => 0, "output" => 20 }, response.usage)
      sent = JSON.parse(requests[0].body)
      assert_equal "/v1/chat/completions", requests[0].path
      assert_equal [{ "role" => "system", "content" => "sys" }, { "role" => "user", "content" => "hi" }], sent["messages"]
      assert_equal [true, { "include_usage" => true }, 50, "m"], sent.values_at("stream", "stream_options", "max_tokens", "model")
      refute requests[0].headers.key?("authorization")
    end

    def test_length_and_reasoning_streams
      response, = complete({ status: 200, chunks: chunks(fixture("length.sse")) })
      assert_equal "length", response.finish_reason
      response, = complete({ status: 200, chunks: chunks(fixture("thinking.sse")) })
      refute_includes response.text, "user is asking", "reasoning deltas are not the answer"
      assert_equal "length", response.finish_reason
    end

    def test_options_and_a_local_token
      _, requests = complete({ status: 200, chunks: [fixture("ok.sse")] }, token: "local-token", temperature: 0)
      assert_equal "Bearer local-token", requests[0].headers["authorization"]
      assert_equal 0, JSON.parse(requests[0].body)["temperature"]
    end

    def test_errors_are_classified
      error = assert_raises(ModelError) { complete({ status: 400, body: fixture("error_400.json") }) }
      assert_equal :invalid, error.kind
      assert_includes error.message, "Expected 'messages' to be an array"
      assert_equal :overloaded, assert_raises(ModelError) { complete({ status: 503, body: "" }) }.kind
      assert_equal :transient, assert_raises(ModelError) { complete({ status: 500, body: "x" }) }.kind
      cut = fixture("ok.sse").byteslice(0, 900)
      assert_equal :transient, assert_raises(ModelError) { complete({ cut: true, chunks: [cut] }) }.kind
      assert_equal :transient, assert_raises(ModelError) { complete({ status: 200, chunks: ["data: {\"error\":{\"message\":\"x\"}}\n\n"] }) }.kind
    end

    def test_a_closed_port_is_transient
      model = Model::OpenAICompatible.new(base_url: "http://127.0.0.1:1/v1", model: "m")
      assert_equal :transient, assert_raises(ModelError) { model.complete(request) }.kind
    end

    def test_plain_http_beyond_loopback_is_refused
      model = Model::OpenAICompatible.new(base_url: "http://10.0.0.1:8081/v1", model: "m")
      assert_raises(ArgumentError) { model.complete(request) }
    end
  end
end
