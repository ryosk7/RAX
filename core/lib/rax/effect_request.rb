# frozen_string_literal: true

require "rax/canonical_json"

module Rax
  # The canonical form of an effect request (design §7.4, "the canonical
  # form of the request", RS CR-1):
  # {cap_kind, resource_id, scope_digest, method, args}.
  #
  # resource_id and scope_digest are the canonical resource identifiers the
  # core resolved from the handle table (for example "repo:acme/app") and the
  # digest of the scope reduction; handle strings never enter the form. For a
  # plain tool ({tool: "web"}) the caller passes cap_kind "tool:web",
  # resource_id "tool:web" and scope_digest nil, which needs no special case
  # here.
  #
  # The instance is deeply frozen: it holds frozen copies of every member
  # (args as a deep copy), so it cannot change after its MAC has been
  # computed.
  #
  # Note: the +method+ member shadows Kernel#method on instances (an
  # instance's method(:canonical) does not work). That is intentional; the
  # design names the field method.
  EffectRequest = Data.define(:cap_kind, :resource_id, :scope_digest, :method, :args) do
    # Validates the members, validates the full canonical form (so a
    # non-UTF-8 member or a non-canonicalisable args is rejected here, not
    # later when #canonical is called), and stores frozen copies of every
    # member (args as a deep copy). CanonicalJSON::Error (an ArgumentError)
    # propagates.
    def initialize(cap_kind:, resource_id:, scope_digest:, method:, args:)
      unless cap_kind.is_a?(String) && !cap_kind.empty?
        raise ArgumentError, "cap_kind must be a non-empty String"
      end
      unless resource_id.is_a?(String) && !resource_id.empty?
        raise ArgumentError, "resource_id must be a non-empty String"
      end
      unless scope_digest.nil? || scope_digest.is_a?(String)
        raise ArgumentError, "scope_digest must be a String or nil"
      end
      unless method.is_a?(String) && !method.empty?
        raise ArgumentError, "method must be a non-empty String"
      end
      unless args.is_a?(Hash)
        raise ArgumentError, "args must be a Hash"
      end
      Rax::CanonicalJSON.generate(
        "cap_kind" => cap_kind,
        "resource_id" => resource_id,
        "scope_digest" => scope_digest,
        "method" => method,
        "args" => args,
      )
      super(
        cap_kind: EffectRequest.deep_copy(cap_kind),
        resource_id: EffectRequest.deep_copy(resource_id),
        scope_digest: EffectRequest.deep_copy(scope_digest),
        method: EffectRequest.deep_copy(method),
        args: EffectRequest.deep_copy(args),
      )
      freeze
    end

    # The canonical JSON text the keyed values of Rax::Keyed are computed
    # over: all five keys are always present, scope_digest as null when nil.
    # The result is the frozen String Rax::CanonicalJSON.generate returns.
    def canonical
      Rax::CanonicalJSON.generate(
        "cap_kind" => cap_kind,
        "resource_id" => resource_id,
        "scope_digest" => scope_digest,
        "method" => method,
        "args" => args,
      )
    end

    # A deep copy with every mutable node frozen. Only nodes CanonicalJSON
    # accepts can reach this: Hash/Array/String plus the immutable scalars.
    def self.deep_copy(value)
      case value
      when Hash
        value.each_with_object({}) { |(key, v), h| h[key.dup.freeze] = deep_copy(v) }.freeze
      when Array
        value.map { |v| deep_copy(v) }.freeze
      when String
        value.dup.freeze
      else
        value # Integer, Float, true, false and nil are immutable
      end
    end
  end
end
