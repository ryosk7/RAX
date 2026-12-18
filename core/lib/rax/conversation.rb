# frozen_string_literal: true

require "json"
require "rax/canonical_json"
require "rax/journal"
require "rax/provider"

module Rax
  # Retries ran out on a retryable error (design §4.3.4): the loop suspends
  # the session with llm_unavailable.
  class LLMUnavailable < StandardError; end

  # The conversation of record and the LLM calls that extend it (design
  # §4.3.1, §4.3.4), kept in the journal:
  #
  # - user_message{text_ref}: the person's task or reply (durable);
  # - observation{tool_use_id, content_ref}: one run_ruby's tool_result,
  #   made durable by the next llm_request;
  # - llm_request{attempt, request_ref, model}: one per HTTP attempt, durable
  #   before the request is sent. request_ref is the blob of the exact
  #   request bytes; its name is the keyed digest of those bytes (7.4);
  # - llm_response{response_ref, stop_reason, usage, model, ttft_ms}: the
  #   provider-native response JSON, unchanged, durable.
  #
  # messages rebuilds the conversation by appending only: the user-side
  # records between two responses form one user message (its tool_result
  # blocks first, in order, then the person's text), and each response adds
  # one assistant message of its stored blocks. Nothing is ever rewritten.
  class Conversation
    def initialize(journal:, provider:, max_attempts: 4, base_delay: 1.0, max_delay: 60.0,
                   sleep: ->(seconds) { Kernel.sleep(seconds) })
      raise ArgumentError, "max_attempts must be a positive Integer" unless max_attempts.is_a?(Integer) && max_attempts.positive?

      @journal = journal
      @provider = provider
      @max_attempts = max_attempts
      @base_delay = base_delay
      @max_delay = max_delay
      @sleep = sleep
    end

    def user_message(text)
      ref = @journal.blobs.put(utf8!(text))
      @journal.append_durable("user_message", text_ref: ref)
    end

    def observation(tool_use_id:, content:)
      raise ArgumentError, "tool_use_id must be a String" unless tool_use_id.is_a?(String)

      ref = @journal.blobs.put(utf8!(content))
      @journal.append("observation", tool_use_id: tool_use_id, content_ref: ref)
    end

    # The conversation of record, rebuilt from the journal; with through,
    # from the records up to and including record n = through (the
    # conversation an llm_request at that position sent).
    def messages(through: nil)
      messages = []
      results = []
      texts = []
      flush = lambda do
        next if results.empty? && texts.empty?

        messages << { "role" => "user", "content" => results + texts }
        results = []
        texts = []
      end
      @journal.records.each do |record|
        break if through && record["n"] > through

        case record["t"]
        when "user_message"
          texts << { "type" => "text", "text" => read_text(record["text_ref"]) }
        when "observation"
          results << { "type" => "tool_result", "tool_use_id" => record["tool_use_id"],
                       "content" => read_text(record["content_ref"]) }
        when "llm_response"
          flush.call
          messages << { "role" => "assistant", "content" => native(record["response_ref"]).fetch("content") }
        end
      end
      flush.call
      messages
    end

    # Sends request with retries; every attempt is its own llm_request
    # record, durable before the bytes leave (design §4.3.4). Returns the
    # LLMResponse of the journaled llm_response. :invalid and :auth raise
    # the ProviderError at once; retryable errors past max_attempts raise
    # LLMUnavailable.
    def call(request, on_event: nil)
      attempt = 0
      begin
        attempt += 1
        body = @provider.serialize(request)
        ref = @journal.blobs.put(body)
        @journal.append_durable("llm_request", attempt: attempt, request_ref: ref, model: request.model)
        completion = @provider.complete(request: request, on_event: on_event)
      rescue ProviderError, TransportError => e
        kind = @provider.classify_error(e)
        raise unless Provider.retryable?(kind)
        raise LLMUnavailable, "#{attempt} attempts failed, the last #{kind}" if attempt >= @max_attempts

        @sleep.call(delay(e, attempt))
        retry
      end
      record(completion)
    end

    private

    def record(completion)
      native = completion.native
      bytes = CanonicalJSON.generate(native)
      ref = @journal.blobs.put(bytes)
      response = @provider.response(native, raw_ref: ref)
      @journal.append_durable("llm_response", response_ref: ref, stop_reason: response.stop_reason,
                                              usage: response.usage, model: response.model, ttft_ms: completion.ttft_ms)
      response
    end

    def delay(error, attempt)
      server = error.respond_to?(:retry_after) ? error.retry_after : nil
      return server if server

      [@base_delay * (2**(attempt - 1)), @max_delay].min
    end

    def read_text(ref)
      text = @journal.blobs.get(ref).force_encoding(Encoding::UTF_8)
      raise JournalCorrupt, "blob #{ref} is not UTF-8 text" unless text.valid_encoding?

      text
    end

    def native(ref)
      parsed = JSON.parse(read_text(ref))
      raise JournalCorrupt, "blob #{ref} is not a response object" unless parsed.is_a?(Hash) && parsed["content"].is_a?(Array)

      parsed
    end

    def utf8!(text)
      unless text.is_a?(String) && text.dup.force_encoding(Encoding::UTF_8).valid_encoding?
        raise ArgumentError, "text must be a UTF-8 String"
      end

      text
    end
  end
end
