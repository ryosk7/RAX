# frozen_string_literal: true

require "json"
require "rax/canonical_json"

module Rax
  # What the loop sends a model (design 6.1). system is a String; messages
  # are {"role" => "user" | "assistant", "content" => String}; stop is an
  # Array of Strings; options are adapter options (JSON values), such as
  # temperature.
  ModelRequest = Data.define(:system, :messages, :max_output_tokens, :stop, :options) do
    def initialize(system:, messages:, max_output_tokens:, stop: [], options: {})
      unless messages.is_a?(Array) && messages.all? { |m| m.is_a?(Hash) && m.keys.sort == %w[content role] }
        raise ArgumentError, "messages are {\"role\", \"content\"} Hashes"
      end
      raise ArgumentError, "a message role is user or assistant" unless messages.all? { |m| %w[user assistant].include?(m["role"]) }

      super
    end

    # The canonical text of the request: what the journal keeps and what a
    # rebuilt conversation must equal byte for byte (S8 acceptance 2).
    def canonical
      CanonicalJSON.generate({ "system" => system, "messages" => messages, "max_output_tokens" => max_output_tokens,
                               "stop" => stop, "options" => options })
    end
  end

  # usage: {"input", "cached_input", "output"}, Integers (0 when the server
  # gives none). raw_ref is set by whoever keeps the raw response.
  ModelResponse = Data.define(:text, :finish_reason, :usage, :raw_ref) do
    def initialize(text:, finish_reason:, usage: { "input" => 0, "cached_input" => 0, "output" => 0 }, raw_ref: nil)
      super
    end

    def to_record
      { "text" => text, "finish_reason" => finish_reason, "usage" => usage }
    end

    def self.from_record(tree)
      new(text: tree.fetch("text"), finish_reason: tree.fetch("finish_reason"), usage: tree.fetch("usage"))
    end
  end

  # A model call failed. kind: :transient (retry), :overloaded (retry
  # later), :invalid (retrying the same request cannot help).
  class ModelError < StandardError
    KINDS = %i[transient overloaded invalid].freeze
    attr_reader :kind

    def initialize(message, kind:)
      raise ArgumentError, "unknown kind #{kind.inspect}" unless KINDS.include?(kind)

      super(message)
      @kind = kind
    end
  end

  # Model adapters: #complete(request) -> ModelResponse, raising ModelError;
  # #name, recorded in model_request records.
  module Model
    # Returns scripted responses in order; used by every test. An entry is a
    # String (the response text), a ModelResponse, or a ModelError to raise.
    class Scripted
      attr_reader :requests

      def initialize(responses, name: "scripted")
        @responses = responses.dup
        @requests = []
        @name = name
      end

      attr_reader :name

      def complete(request)
        @requests << request
        raise ModelError.new("the script has no more responses", kind: :invalid) if @responses.empty?

        entry = @responses.shift
        raise entry if entry.is_a?(ModelError)

        entry.is_a?(ModelResponse) ? entry : ModelResponse.new(text: entry, finish_reason: "stop")
      end
    end

    # Returns the responses a session's journal recorded, in order; used by
    # recovery and audit (design 6.1, 7.6).
    class Replay
      def initialize(records, blobs)
        @responses = records.select { |r| r["t"] == "model_response" }.map do |record|
          ModelResponse.from_record(JSON.parse(blobs.get(record["response_ref"]).dup.force_encoding(Encoding::UTF_8)))
        end
      end

      def name
        "replay"
      end

      def complete(_request)
        raise ModelError.new("the journal has no more model responses", kind: :invalid) if @responses.empty?

        @responses.shift
      end
    end
  end
end

require "rax/model/openai_compatible"
