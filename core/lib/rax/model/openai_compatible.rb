# frozen_string_literal: true

require "json"
require "rax/http_transport"
require "rax/sse"

module Rax
  module Model
    # Chat Completions, streamed, from a local server (llama.cpp, vLLM,
    # Ollama) over Rax::HTTPTransport and Rax::SSE (design 6.1). The
    # transport allows plain http only to loopback. No credential is sent
    # unless the configuration names a local token.
    class OpenAICompatible
      MAX_RESPONSE_BYTES = 1 << 20
      INVALID_STATUSES = [400, 401, 403, 404, 413, 422].freeze
      OVERLOADED_STATUSES = [429, 503, 529].freeze

      attr_reader :name

      # base_url: "http://127.0.0.1:8080/v1"; model: the server's model id.
      def initialize(base_url:, model:, transport: HTTPTransport.new, token: nil, name: "openai_compatible")
        @url = "#{base_url.chomp("/")}/chat/completions"
        @model = model
        @transport = transport
        @token = token
        @name = name
      end

      def complete(request)
        body = JSON.generate(payload(request))
        headers = { "content-type" => "application/json", "accept" => "text/event-stream" }
        headers["authorization"] = "Bearer #{@token}" if @token
        stream = Stream.new
        response = begin
          @transport.post(@url, headers: headers, body: body) { |chunk| stream.feed(chunk) }
        rescue TransportError => e
          raise ModelError.new("the connection to the model failed (#{e.message[0, 200]})", kind: :transient)
        end
        failed!(response) unless (200..299).cover?(response.status)

        stream.response
      end

      def payload(request)
        messages = [{ "role" => "system", "content" => request.system }] + request.messages
        body = { "model" => @model, "messages" => messages, "max_tokens" => request.max_output_tokens,
                 "stream" => true, "stream_options" => { "include_usage" => true } }
        body["stop"] = request.stop unless request.stop.empty?
        request.options.merge(body)
      end

      private

      def failed!(response)
        detail = begin
          JSON.parse(response.body.to_s).dig("error", "message").to_s
        rescue JSON::ParserError
          ""
        end
        message = "the model server answered #{response.status}#{": #{detail[0, 300]}" unless detail.empty?}"
        kind =
          if INVALID_STATUSES.include?(response.status) then :invalid
          elsif OVERLOADED_STATUSES.include?(response.status) then :overloaded
          else :transient
          end
        raise ModelError.new(message, kind: kind)
      end

      # Accumulates the content deltas of a stream. Reasoning deltas
      # (reasoning_content) are not part of the answer and are dropped.
      class Stream
        def initialize
          @sse = SSE.new
          @text = +""
          @finish_reason = nil
          @usage = nil
          @done = false
        end

        def feed(chunk)
          @sse.feed(chunk) { |event| event(event.data) }
        end

        def response
          raise ModelError.new("the stream ended before the response did", kind: :transient) unless @finish_reason

          usage = @usage || {}
          ModelResponse.new(
            text: @text,
            finish_reason: @finish_reason,
            usage: { "input" => count(usage["prompt_tokens"]),
                     "cached_input" => count(usage.dig("prompt_tokens_details", "cached_tokens")),
                     "output" => count(usage["completion_tokens"]) },
          )
        end

        private

        def event(data)
          return @done = true if data == "[DONE]"

          tree = begin
            JSON.parse(data)
          rescue JSON::ParserError
            raise ModelError.new("the stream carried something other than JSON", kind: :transient)
          end
          if tree.is_a?(Hash) && tree["error"]
            message = tree["error"].is_a?(Hash) ? tree["error"]["message"].to_s : tree["error"].to_s
            raise ModelError.new("the model server reported an error in the stream: #{message[0, 300]}", kind: :transient)
          end
          @usage = tree["usage"] if tree["usage"].is_a?(Hash)
          choice = tree["choices"]&.first
          return unless choice.is_a?(Hash)

          content = choice.dig("delta", "content")
          if content.is_a?(String)
            @text << content
            raise ModelError.new("the response is larger than #{MAX_RESPONSE_BYTES} bytes", kind: :invalid) if @text.bytesize > MAX_RESPONSE_BYTES
          end
          @finish_reason = choice["finish_reason"] if choice["finish_reason"].is_a?(String)
        end

        def count(value)
          value.is_a?(Integer) && value >= 0 ? value : 0
        end
      end
      private_constant :Stream
    end
  end
end
