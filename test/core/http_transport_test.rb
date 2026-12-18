# frozen_string_literal: true

require "test_helper"
require "support/fake_http_server"
require "rax/http_transport"

module Rax
  class HTTPTransportTest < Minitest::Test
    def serve(*script)
      server = FakeHTTPServer.new(script)
      yield server
    ensure
      server&.close
    end

    def test_streams_a_2xx_body_and_sends_the_body_unchanged
      serve({ status: 200, chunks: ["ab", "cd"] }) do |server|
        chunks = []
        response = HTTPTransport.new.post(server.url, headers: { "x-test" => "1" }, body: "{\"a\":1}") { |c| chunks << c }
        assert_equal 200, response.status
        assert_nil response.body
        assert_equal "abcd", chunks.join
        assert_equal "{\"a\":1}", server.requests[0].body
        assert_equal "1", server.requests[0].headers["x-test"]
        assert_equal "identity", server.requests[0].headers["accept-encoding"]
      end
    end

    # A 3xx is the response the caller gets: never followed (design §4.3.3).
    def test_redirects_are_not_followed
      serve({ status: 307, headers: { "location" => "http://127.0.0.1:1/elsewhere" }, body: "" }) do |server|
        response = HTTPTransport.new.post(server.url, headers: {}, body: "x") { flunk "no body chunks for a 3xx" }
        assert_equal 307, response.status
        assert_equal 1, server.requests.length
      end
    end

    # The transport never retries on its own: one failure, one request.
    def test_an_error_status_is_returned_once_without_retry
      serve({ status: 503, body: "{\"type\":\"error\"}" }, { status: 200, chunks: ["never"] }) do |server|
        response = HTTPTransport.new.post(server.url, headers: {}, body: "x") { flunk }
        assert_equal 503, response.status
        assert_equal "{\"type\":\"error\"}", response.body
        assert_equal 1, server.requests.length
      end
    end

    def test_a_broken_stream_is_a_transport_error
      serve({ cut: true, chunks: ["data: 1\n\n"] }) do |server|
        assert_raises(TransportError) { HTTPTransport.new.post(server.url, headers: {}, body: "x") { |_| } }
      end
    end

    def test_a_refused_connection_is_a_transport_error
      port = TCPServer.open("127.0.0.1", 0) { |s| s.addr[1] }
      assert_raises(TransportError) do
        HTTPTransport.new(open_timeout: 2).post("http://127.0.0.1:#{port}/", headers: {}, body: "x") { |_| }
      end
    end

    # A proxy in the environment is ignored: the request goes straight to
    # the configured host.
    def test_environment_proxies_are_ignored
      saved = %w[http_proxy HTTP_PROXY https_proxy HTTPS_PROXY no_proxy NO_PROXY].to_h { |k| [k, ENV[k]] }
      serve({ status: 200, chunks: ["ok"] }) do |server|
        ENV["http_proxy"] = ENV["HTTP_PROXY"] = "http://127.0.0.1:9"
        ENV.delete("no_proxy")
        ENV.delete("NO_PROXY")
        chunks = []
        HTTPTransport.new.post(server.url, headers: {}, body: "x") { |c| chunks << c }
        assert_equal "ok", chunks.join
      end
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end

    # A failed name lookup raises Socket::ResolutionError, a SocketError; it
    # must become a TransportError so the caller retries it. (The lookup
    # itself cannot run here: tests never leave loopback.)
    def test_a_failed_name_lookup_is_a_transport_error_class
      assert HTTPTransport::NETWORK_ERRORS.any? { |family| Socket::ResolutionError <= family }
      assert HTTPTransport::NETWORK_ERRORS.none? { |family| family == StandardError }
    end

    def test_plain_http_only_to_loopback
      error = assert_raises(ArgumentError) do
        HTTPTransport.new.post("http://api.example.com/v1/messages", headers: {}, body: "x") { |_| }
      end
      assert_match(/loopback/, error.message)
      assert_raises(ArgumentError) { HTTPTransport.new.post("ftp://127.0.0.1/", headers: {}, body: "x") { |_| } }
    end
  end
end
