# frozen_string_literal: true

require "rax/llm"
require "rax/http_transport"

module Rax
  # A provider call failed. kind is the classification of design §4.3.1:
  # :rate_limited, :overloaded and :transient are retried by the caller;
  # :invalid and :auth are not. retry_after is the server's wait in seconds,
  # or nil.
  class ProviderError < StandardError
    KINDS = %i[rate_limited overloaded transient invalid auth refusal].freeze

    attr_reader :kind, :status, :retry_after

    def initialize(message, kind:, status: nil, retry_after: nil)
      raise ArgumentError, "unknown kind #{kind.inspect}" unless KINDS.include?(kind)

      super(message)
      @kind = kind
      @status = status
      @retry_after = retry_after
    end
  end

  # The interface every provider adapter implements (design §4.3.1):
  #
  #   serialize(request)  -> String   the exact request body, a pure function
  #                                   of the LLMRequest (markers included)
  #   complete(request:, on_event: nil) -> Provider::Completion
  #   response(native, raw_ref:) -> LLMResponse
  #   classify_error(error) -> one of ProviderError::KINDS
  #
  # complete returns the provider-native response JSON as a Hash (for a
  # stream, assembled into what the non-streaming call returns) so the
  # caller can store it unchanged before it builds the LLMResponse from it.
  module Provider
    Completion = Data.define(:native, :ttft_ms)

    RETRYABLE = %i[rate_limited overloaded transient].freeze

    def self.retryable?(kind)
      RETRYABLE.include?(kind)
    end
  end
end
