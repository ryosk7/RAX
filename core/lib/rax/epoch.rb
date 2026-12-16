# frozen_string_literal: true

require "digest"
require "json"
require "rax/canonical_json"

module Rax
  # The epoch (design §7.9): every version that affects a guest's execution,
  # identified by content digests rather than version strings alone.
  #
  # An epoch groups the bundle (the pinned Ruby install and the vendored
  # gems), the guest runtime, the helper runtime, the protocol, the sandbox
  # profile and the tool manifests. A journal records the epoch_id of the
  # turn it journaled, and replay runs that turn with exactly that epoch;
  # any change to one of the parts is a new epoch.
  #
  # The descriptor is the content of epochs/<epoch_id>.json (design §7.1);
  # writing the file is the next task.
  module Epoch
    # A document is not the descriptor its own fields say it is: the
    # epoch_id does not match the recomputation, or the bytes are not the
    # canonical serialisation of those fields.
    class Mismatch < StandardError; end

    DIGEST = /\Asha256:[0-9a-f]{64}\z/
    PROTOCOL = /\Arax\/\d+\.\d+\z/

    # The epoch bundle (design §7.9 "bundle"): the pinned Ruby install and
    # the vendored gems, identified by their content digests.
    Bundle = Data.define(:digest, :ruby, :gems_lock_digest, :prism_version, :json_version) do
      def initialize(digest:, ruby:, gems_lock_digest:, prism_version:, json_version:)
        Epoch.check_digest("bundle.digest", digest)
        Epoch.check_bundle_ruby("bundle.ruby", ruby)
        Epoch.check_digest("bundle.gems_lock_digest", gems_lock_digest)
        Epoch.check_version("bundle.prism_version", prism_version)
        Epoch.check_version("bundle.json_version", json_version)
        super(digest: Epoch.freeze_copy(digest), ruby: ruby,
              gems_lock_digest: Epoch.freeze_copy(gems_lock_digest),
              prism_version: Epoch.freeze_copy(prism_version),
              json_version: Epoch.freeze_copy(json_version))
        freeze
      end
    end

    # The pinned Ruby install inside a bundle.
    class Bundle
      Ruby = Data.define(:version, :platform, :prefix_digest) do
        def initialize(version:, platform:, prefix_digest:)
          Epoch.check_version("bundle.ruby.version", version)
          Epoch.check_version("bundle.ruby.platform", platform)
          Epoch.check_digest("bundle.ruby.prefix_digest", prefix_digest)
          super(version: Epoch.freeze_copy(version), platform: Epoch.freeze_copy(platform),
                prefix_digest: Epoch.freeze_copy(prefix_digest))
          freeze
        end
      end
    end

    # The epoch descriptor, with the fields of design §7.9. Construction
    # validates every field; all Strings are frozen copies (a descriptor
    # cannot change after its epoch_id has been computed).
    Descriptor = Data.define(
      :bundle, :guest_runtime_digest, :helper_runtime_digest, :protocol,
      :sandbox_profile_digest, :tool_manifest_digest
    ) do
      def initialize(bundle:, guest_runtime_digest:, helper_runtime_digest:, protocol:,
                     sandbox_profile_digest:, tool_manifest_digest:)
        Epoch.check_bundle("bundle", bundle)
        Epoch.check_digest("guest_runtime_digest", guest_runtime_digest)
        Epoch.check_digest("helper_runtime_digest", helper_runtime_digest)
        Epoch.check_protocol("protocol", protocol)
        Epoch.check_digest("sandbox_profile_digest", sandbox_profile_digest)
        Epoch.check_digest("tool_manifest_digest", tool_manifest_digest)
        super(bundle: bundle, guest_runtime_digest: Epoch.freeze_copy(guest_runtime_digest),
              helper_runtime_digest: Epoch.freeze_copy(helper_runtime_digest),
              protocol: Epoch.freeze_copy(protocol),
              sandbox_profile_digest: Epoch.freeze_copy(sandbox_profile_digest),
              tool_manifest_digest: Epoch.freeze_copy(tool_manifest_digest))
        freeze
      end

      # The JSON shape of design §7.9: String keys, nested exactly as the
      # design's object (no epoch_id inside).
      def to_h
        {
          "bundle" => {
            "digest" => bundle.digest,
            "ruby" => {
              "version" => bundle.ruby.version,
              "platform" => bundle.ruby.platform,
              "prefix_digest" => bundle.ruby.prefix_digest,
            },
            "gems_lock_digest" => bundle.gems_lock_digest,
            "prism_version" => bundle.prism_version,
            "json_version" => bundle.json_version,
          },
          "guest_runtime_digest" => guest_runtime_digest,
          "helper_runtime_digest" => helper_runtime_digest,
          "protocol" => protocol,
          "sandbox_profile_digest" => sandbox_profile_digest,
          "tool_manifest_digest" => tool_manifest_digest,
        }
      end

      # "ep_" plus the first 16 hex digits of SHA-256 of the canonical
      # JSON of to_h: a function of every field and nothing else
      # (guarantee G2).
      def epoch_id
        ("ep_" + Digest::SHA256.hexdigest(Rax::CanonicalJSON.generate(to_h))[0, 16]).freeze
      end

      # The content of epochs/<epoch_id>.json (design §7.1).
      def to_json_document
        Rax::CanonicalJSON.generate(to_h.merge("epoch_id" => epoch_id))
      end

      # Rebuild a descriptor from the bytes of an epoch document. Raises
      # Mismatch when the top level is not an object, the bundle or
      # bundle.ruby object is missing, the epoch_id does not match the
      # fields, or the bytes are not the canonical serialisation of those
      # fields. An invalid field value (for example a digest string that
      # does not match /\Asha256:[0-9a-f]{64}\z/) raises ArgumentError from
      # the construction.
      #
      # A document read as binary (File.binread) is read as UTF-8: a copy is
      # tagged UTF-8 (the caller's String is left alone) and rejected only if
      # its bytes are not valid UTF-8 or not canonical.
      def self.from_document(string)
        unless string.encoding == Encoding::UTF_8
          string = string.dup.force_encoding(Encoding::UTF_8)
        end
        unless string.valid_encoding?
          raise Mismatch, "Epoch: the document is not valid UTF-8"
        end
        doc =
          begin
            JSON.parse(string)
          rescue JSON::ParserError => e
            raise Mismatch, "Epoch: not a JSON document: #{e.message}"
          end
        unless doc.is_a?(Hash)
          raise Mismatch, "Epoch: the document top level must be a JSON object"
        end
        bundle_doc = doc["bundle"]
        ruby_doc = bundle_doc.is_a?(Hash) ? bundle_doc["ruby"] : nil
        unless bundle_doc.is_a?(Hash) && ruby_doc.is_a?(Hash)
          raise Mismatch, "Epoch: the document must hold the bundle and bundle.ruby objects"
        end
        descriptor = new(
          bundle: Bundle.new(
            digest: bundle_doc["digest"],
            ruby: Bundle::Ruby.new(
              version: ruby_doc["version"],
              platform: ruby_doc["platform"],
              prefix_digest: ruby_doc["prefix_digest"]
            ),
            gems_lock_digest: bundle_doc["gems_lock_digest"],
            prism_version: bundle_doc["prism_version"],
            json_version: bundle_doc["json_version"]
          ),
          guest_runtime_digest: doc["guest_runtime_digest"],
          helper_runtime_digest: doc["helper_runtime_digest"],
          protocol: doc["protocol"],
          sandbox_profile_digest: doc["sandbox_profile_digest"],
          tool_manifest_digest: doc["tool_manifest_digest"]
        )
        unless descriptor.epoch_id == doc["epoch_id"]
          raise Mismatch, "Epoch: the epoch_id does not match the document's fields"
        end
        unless descriptor.to_json_document == string
          raise Mismatch, "Epoch: the document is not the canonical serialisation of its fields"
        end
        descriptor
      end
    end

    # The field validators are public: the Data classes' initializers call
    # them on the module (private module methods cannot be called with an
    # explicit receiver).
    class << self
      def check_digest(name, value)
        return if value.is_a?(String) && valid_utf8?(value) && DIGEST.match?(value)

        raise ArgumentError, "Epoch #{name}: must be a UTF-8 String matching #{DIGEST}"
      end

      def check_version(name, value)
        return if value.is_a?(String) && !value.empty? && valid_utf8?(value)

        raise ArgumentError, "Epoch #{name}: must be a non-empty valid-UTF-8 String"
      end

      def check_protocol(name, value)
        return if value.is_a?(String) && valid_utf8?(value) && PROTOCOL.match?(value)

        raise ArgumentError, "Epoch #{name}: must be a UTF-8 String matching #{PROTOCOL}"
      end

      def check_bundle_ruby(name, value)
        return if value.is_a?(Bundle::Ruby)

        raise ArgumentError, "Epoch #{name}: must be a Rax::Epoch::Bundle::Ruby"
      end

      def check_bundle(name, value)
        return if value.is_a?(Bundle)

        raise ArgumentError, "Epoch #{name}: must be a Rax::Epoch::Bundle"
      end

      # The hashed content goes through Rax::CanonicalJSON, which rejects
      # invalid strings; the construction promises ArgumentError instead.
      def valid_utf8?(value)
        (value.encoding == Encoding::UTF_8 || value.encoding == Encoding::US_ASCII) &&
          value.valid_encoding?
      end

      def freeze_copy(string)
        string.frozen? ? string : string.dup.freeze
      end
    end
  end
end
