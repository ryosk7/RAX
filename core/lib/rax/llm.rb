# frozen_string_literal: true

module Rax
  # One LLM call as the loop asks for it (design §4.3.1). messages is the
  # conversation of record: provider-native messages with no cache_control.
  # cache_breakpoints names where the adapter places the markers at
  # serialization, so the request bytes are a pure function of the record
  # and the placement: :system (the last system block, BP1) and
  # :last_message (the last block of the last message, BP2) (design §4.4).
  # Hash keys are Strings throughout, as JSON gives them.
  CACHE_BREAKPOINTS = %i[system last_message].freeze

  LLMRequest = Data.define(:model, :system_blocks, :tools, :messages, :cache_breakpoints, :max_output_tokens, :options) do
    def initialize(model:, system_blocks:, tools:, messages:, max_output_tokens:, cache_breakpoints: [], options: {})
      raise ArgumentError, "model must be a String" unless model.is_a?(String)
      raise ArgumentError, "max_output_tokens must be a positive Integer" unless max_output_tokens.is_a?(Integer) && max_output_tokens.positive?
      raise ArgumentError, "system_blocks, tools and messages must be Arrays" unless [system_blocks, tools, messages].all?(Array)
      raise ArgumentError, "options must be a Hash" unless options.is_a?(Hash)
      unless cache_breakpoints.is_a?(Array) && (cache_breakpoints - CACHE_BREAKPOINTS).empty?
        raise ArgumentError, "cache_breakpoints must be a subset of #{CACHE_BREAKPOINTS.inspect}"
      end

      super
    end
  end

  # A complete response (design §4.3.1). content holds the provider's native
  # blocks unchanged; tool_calls are [{"id", "name", "input"}] taken from
  # content; usage is {"input", "cache_read", "cache_write", "output"};
  # raw_ref is the blob of the stored response JSON once journaled.
  LLMResponse = Data.define(:raw_ref, :content, :stop_reason, :stop_details, :tool_calls, :usage, :model, :response_id)
end
