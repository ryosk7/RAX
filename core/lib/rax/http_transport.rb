# frozen_string_literal: true

require "net/http"
require "openssl"
require "uri"

module Rax
  # The connection failed, broke or timed out before a complete response
  # arrived. Never retried here: the caller decides (design §4.3.4).
  class TransportError < StandardError; end

  # The one HTTP transport every provider adapter sits on (design §4.3.3,
  # D-0003): Net::HTTP from the standard library, TLS with certificate
  # verification, a JSON request body, the response body read as a stream.
  #
  # It never retries on its own (Net::HTTP's retry of idempotent requests is
  # off) and never follows redirects: a 3xx is the response the caller
  # gets. Plain http is accepted only for loopback hosts, so a credential in
  # a header never crosses the network unencrypted. Proxies are never taken
  # from the environment (http_proxy and friends): the core's egress is its
  # configuration, not whatever environment it was started in.
  class HTTPTransport
    Response = Data.define(:status, :headers, :body)
    LOOPBACK = %w[127.0.0.1 ::1 [::1] localhost].freeze
    MAX_ERROR_BODY = 1 << 20
    # Everything Net::HTTP raises for a failed, broken or timed-out
    # connection; SocketError covers a failed name lookup
    # (Socket::ResolutionError on Ruby 4.0).
    NETWORK_ERRORS = [IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError,
                      Net::HTTPBadResponse, Net::ProtocolError].freeze

    # proxy: nil, or an explicit http(s) proxy URL from the configuration.
    def initialize(open_timeout: 30, read_timeout: 600, proxy: nil)
      @open_timeout = open_timeout
      @read_timeout = read_timeout
      @proxy = proxy && URI.parse(proxy)
      raise ArgumentError, "proxy must be an http(s) URL" if @proxy && !@proxy.is_a?(URI::HTTP)
    end

    # POSTs body to url. A 2xx response's body is yielded chunk by chunk to
    # the block and Response#body is nil; any other status's body is read
    # (at most MAX_ERROR_BODY bytes) into Response#body. headers of the
    # response have lowercase names.
    def post(url, headers:, body:, &on_chunk)
      uri = parse(url)
      http = if @proxy
               Net::HTTP.new(uri.host, uri.port, @proxy.host, @proxy.port, @proxy.user, @proxy.password)
             else
               Net::HTTP.new(uri.host, uri.port, nil)
             end
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = @open_timeout
      http.read_timeout = @read_timeout
      http.max_retries = 0
      request = Net::HTTP::Post.new(uri.request_uri)
      # identity: a compressed stream would be buffered by the decoder.
      request["accept-encoding"] = "identity"
      headers.each { |name, value| request[name] = value }
      request.body = body
      result = nil
      http.start do
        http.request(request) do |response|
          result = read(response, &on_chunk)
        end
      end
      result
    rescue TransportError
      raise
    rescue *NETWORK_ERRORS => e
      raise TransportError, "#{e.class}: #{e.message}"
    end

    private

    def parse(url)
      uri = URI.parse(url)
      raise ArgumentError, "only http and https URLs" unless uri.is_a?(URI::HTTP)
      if uri.scheme == "http" && !LOOPBACK.include?(uri.host)
        raise ArgumentError, "plain http is allowed only for loopback hosts"
      end

      uri
    end

    def read(response, &on_chunk)
      status = response.code.to_i
      headers = response.each_header.to_h { |name, value| [name.downcase, value] }
      if (200..299).cover?(status)
        response.read_body { |chunk| on_chunk.call(chunk) }
        Response.new(status: status, headers: headers, body: nil)
      else
        body = +"".b
        response.read_body do |chunk|
          body << chunk.b.byteslice(0, MAX_ERROR_BODY - body.bytesize) if body.bytesize < MAX_ERROR_BODY
        end
        Response.new(status: status, headers: headers, body: body)
      end
    end
  end
end
