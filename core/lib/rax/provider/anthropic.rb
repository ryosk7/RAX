# frozen_string_literal: true

require "json"
require "rax/canonical_json"
require "rax/provider"
require "rax/sse"

module Rax
  module Provider
    # The native Anthropic Messages API (design §4.3.3, D-0004), over the
    # shared HTTPTransport. It writes the request shape, assembles the SSE
    # stream into the JSON a non-streaming call returns, and classifies
    # errors. Never the OpenAI compatibility layer.
    class Anthropic
      DEFAULT_URL = "https://api.anthropic.com/v1/messages"
      API_VERSION = "2026-10-21"
      EPHEMERAL = { "type" => "ephemeral" }.freeze
      OWN_KEYS = %w[model max_tokens stream system tools messages].freeze

      # api_key is called once per request and its value goes only into the
      # request header (design §4.3.3: the key comes from the Vault at call
      # time). monotonic returns seconds for the time to first token.
      def initialize(api_key:, transport: HTTPTransport.new, url: DEFAULT_URL, version: API_VERSION,
                     monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        raise ArgumentError, "api_key must respond to call" unless api_key.respond_to?(:call)

        @api_key = api_key
        @transport = transport
        @url = url
        @version = version
        @monotonic = monotonic
      end

      # The request body bytes: CanonicalJSON, so the same LLMRequest always
      # gives the same bytes. Cache markers are placed here, by position,
      # and never stored in the conversation of record (design §4.3.1).
      def serialize(request)
        clash = request.options.keys.map(&:to_s) & OWN_KEYS
        raise ArgumentError, "options must not set #{clash.join(", ")}" unless clash.empty?

        system = request.system_blocks
        messages = request.messages
        request.cache_breakpoints.each do |point|
          case point
          when :system then system = mark_last(system, "system_blocks")
          when :last_message then messages = mark_last_message(messages)
          end
        end
        body = {}
        request.options.each { |key, value| body[key.to_s] = value }
        body["model"] = request.model
        body["max_tokens"] = request.max_output_tokens
        body["stream"] = true
        body["system"] = system unless system.empty?
        body["tools"] = request.tools unless request.tools.empty?
        body["messages"] = messages
        CanonicalJSON.generate(body)
      end

      def complete(request:, on_event: nil)
        body = serialize(request)
        headers = {
          "content-type" => "application/json",
          "accept" => "text/event-stream",
          "anthropic-version" => @version,
          "x-api-key" => @api_key.call,
        }
        started = @monotonic.call
        stream = Stream.new(started: started, monotonic: @monotonic, on_event: on_event)
        parser = SSE.new
        response = @transport.post(@url, headers: headers, body: body) do |chunk|
          parser.feed(chunk) { |event| stream.handle(event) }
        end
        raise http_error(response) unless (200..299).cover?(response.status)

        stream.finish
      end

      # The LLMResponse of a stored native response.
      def response(native, raw_ref:)
        content = native.fetch("content")
        usage = native["usage"] || {}
        LLMResponse.new(
          raw_ref: raw_ref,
          content: content,
          stop_reason: native["stop_reason"],
          stop_details: native["stop_details"],
          tool_calls: content.select { |block| block["type"] == "tool_use" }
                             .map { |block| block.slice("id", "name", "input") },
          usage: {
            "input" => usage["input_tokens"] || 0,
            "cache_read" => usage["cache_read_input_tokens"] || 0,
            "cache_write" => usage["cache_creation_input_tokens"] || 0,
            "output" => usage["output_tokens"] || 0,
          },
          model: native["model"],
          response_id: native["id"],
        )
      end

      def classify_error(error)
        case error
        when ProviderError then error.kind
        when TransportError then :transient
        else :invalid
        end
      end

      private

      def mark_last(blocks, what)
        raise ArgumentError, "#{what} is empty: no block to mark" if blocks.empty?

        blocks[0...-1] + [marked(blocks.last)]
      end

      def mark_last_message(messages)
        raise ArgumentError, "messages is empty: no block to mark" if messages.empty?

        last = messages.last
        content = last["content"]
        raise ArgumentError, "the last message's content must be a non-empty Array of blocks" unless content.is_a?(Array) && !content.empty?

        messages[0...-1] + [last.merge("content" => content[0...-1] + [marked(content.last)])]
      end

      def marked(block)
        raise ArgumentError, "the conversation of record must not hold cache_control" if block.key?("cache_control")

        block.merge("cache_control" => EPHEMERAL)
      end

      def http_error(response)
        error = parse_error_body(response.body)
        type = error["type"]
        kind =
          if response.headers["x-should-retry"] == "false" then :invalid
          elsif type == "overloaded_error" || response.status == 529 then :overloaded
          elsif response.status == 429
            # A spend cap answers 429 too, keeps failing and is not retried.
            error.dig("details", "error_code") == "enforced_spend_limit_reached" ? :invalid : :rate_limited
          elsif [401, 402, 403].include?(response.status) then :auth
          elsif [408, 409].include?(response.status) || response.status >= 500 then :transient
          else :invalid # 3xx (never followed) and the other 4xx
          end
        ProviderError.new("HTTP #{response.status} #{type}".rstrip, kind: kind, status: response.status,
                                                                     retry_after: retry_after(response.headers["retry-after"]))
      end

      def parse_error_body(body)
        parsed = JSON.parse(body.to_s.dup.force_encoding(Encoding::UTF_8))
        parsed.is_a?(Hash) && parsed["error"].is_a?(Hash) ? parsed["error"] : {}
      rescue JSON::ParserError
        {}
      end

      # retry-after in seconds; an HTTP date or anything else gives nil.
      def retry_after(value)
        return nil unless value.is_a?(String) && value.match?(/\A\d+(\.\d+)?\z/)

        value.to_f
      end

      # Assembles one stream into the non-streaming message (design §4.3.3,
      # the Messages streaming format): message_start, then per block
      # content_block_start, deltas and content_block_stop, then
      # message_delta and message_stop. ping and unknown event types are
      # ignored; an error event raises; a stream without message_stop is
      # cut and transient.
      class Stream
        def initialize(started:, monotonic:, on_event:)
          @started = started
          @monotonic = monotonic
          @on_event = on_event
          @message = nil
          @partial = {}
          @stopped = false
          @ttft_ms = nil # time to the first content block
        end

        def handle(event)
          data = parse(event.data)
          @on_event&.call(data)
          case data["type"]
          when "message_start" then start(data)
          when "content_block_start" then block_start(data)
          when "content_block_delta" then block_delta(data)
          when "content_block_stop" then block_stop(data)
          when "message_delta" then message_delta(data)
          when "message_stop" then @stopped = true
          when "error" then raise stream_error(data)
          end
        end

        def finish
          unless @stopped
            raise ProviderError.new("the stream ended before message_stop", kind: :transient)
          end
          invalid!("message_stop without message_start") unless @message
          unless (@closed || []).length == @message["content"].length
            invalid!("a content block was never stopped")
          end
          if @truncated && !(@message["stop_reason"] == "max_tokens" && @truncated == [@message["content"].length - 1])
            raise ProviderError.new("tool input is not JSON", kind: :invalid)
          end

          Completion.new(native: @message, ttft_ms: @ttft_ms)
        end

        private

        def parse(data)
          parsed = JSON.parse(data)
          raise ProviderError.new("a stream event is not an object", kind: :invalid) unless parsed.is_a?(Hash)

          parsed
        rescue JSON::ParserError
          raise ProviderError.new("a stream event is not JSON", kind: :invalid)
        end

        def start(data)
          invalid!("message_start twice") if @message
          message = data["message"]
          invalid!("message_start without a message") unless message.is_a?(Hash) && message["content"] == []
          @message = message
        end

        def block_start(data)
          content = message!["content"]
          block = data["content_block"]
          invalid!("content_block_start out of order") unless data["index"] == content.length && block.is_a?(Hash)
          @ttft_ms ||= ((@monotonic.call - @started) * 1000).round
          content << block.dup
          @partial[data["index"]] = +"" if %w[tool_use server_tool_use].include?(block["type"])
        end

        def block_delta(data)
          block = open_block(data["index"])
          delta = data["delta"]
          invalid!("content_block_delta without a delta") unless delta.is_a?(Hash)
          case delta["type"]
          when "text_delta" then append(block, "text", delta["text"])
          when "thinking_delta" then append(block, "thinking", delta["thinking"])
          when "signature_delta" then block["signature"] = string!(delta["signature"])
          when "citations_delta" then (block["citations"] ||= []) << delta["citation"]
          when "input_json_delta"
            partial = @partial[data["index"]]
            invalid!("input_json_delta for a block without input") unless partial
            partial << string!(delta["partial_json"])
          else
            # A delta RAX cannot apply would leave the stored block unlike
            # what the API produced (design §4.3.1).
            invalid!("unknown delta type #{delta["type"].to_s[0, 40]}")
          end
        end

        def block_stop(data)
          index = data["index"]
          block = open_block(index)
          partial = @partial.delete(index)
          if partial
            input = parse_input(partial)
            if input
              block["input"] = input
            else
              # Cut by max_tokens: the block keeps the empty input it opened
              # with; finish accepts this only for the last block of a
              # max_tokens response, which never runs (design §4.3.2).
              (@truncated ||= []) << index
            end
          end
          (@closed ||= []) << index
        end

        def message_delta(data)
          delta = data["delta"]
          message!.merge!(delta) if delta.is_a?(Hash)
          usage = data["usage"]
          # message_delta usage is cumulative (Messages streaming docs).
          message!["usage"] = (message!["usage"] || {}).merge(usage) if usage.is_a?(Hash)
        end

        def open_block(index)
          content = message!["content"]
          invalid!("delta for a block that is not open") unless index.is_a?(Integer) && index < content.length && !(@closed || []).include?(index)
          content[index]
        end

        # The parsed input object, or nil when the JSON is incomplete.
        def parse_input(partial)
          return {} if partial.empty?

          input = JSON.parse(partial)
          invalid!("tool input is not an object") unless input.is_a?(Hash)
          input
        rescue JSON::ParserError
          nil
        end

        def append(block, field, text)
          block[field] = (block[field] || "") + string!(text)
        end

        def string!(value)
          invalid!("a delta value is not a String") unless value.is_a?(String)
          value
        end

        def message!
          @message || invalid!("an event before message_start")
        end

        def stream_error(data)
          error = data["error"].is_a?(Hash) ? data["error"] : {}
          kind = case error["type"]
                 when "overloaded_error" then :overloaded
                 when "rate_limit_error" then :rate_limited
                 when "api_error", "timeout_error" then :transient
                 else :invalid
                 end
          ProviderError.new("stream error #{error["type"].to_s[0, 40]}", kind: kind)
        end

        def invalid!(what)
          raise ProviderError.new(what, kind: :invalid)
        end
      end
      private_constant :Stream
    end
  end
end
