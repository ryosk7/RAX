# frozen_string_literal: true

require "test_helper"
require "digest"
require "json"
require "rax/epoch"

module Rax
  # Covers the acceptance criteria of the spec "Deterministic tree digests
  # and the epoch descriptor", Epoch part: the epoch_id is a function of
  # every descriptor field and nothing else (guarantee G2), the document
  # round trip is exact, and a document that is not what its own fields say
  # it is is rejected with Mismatch.
  class EpochTest < Minitest::Test
    # The canonical JSON of the fixed descriptor's to_h, written out by
    # hand (key order by UTF-8 bytes). The known-answer epoch_id is
    # computed in the test from this literal, so a change to the hashed
    # shape or to Rax::CanonicalJSON is caught.
    KNOWN_CANONICAL = '{"bundle":{"digest":"sha256:' \
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" \
      '","gems_lock_digest":"sha256:' \
      "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc" \
      '","json_version":"2.21.2","prism_version":"1.9.0","ruby":{"platform":"x86_64-linux",' \
      '"prefix_digest":"sha256:' \
      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" \
      '","version":"4.0.7"}},"guest_runtime_digest":"sha256:' \
      "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd" \
      '","helper_runtime_digest":"sha256:' \
      "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" \
      '","protocol":"rax/2.0","sandbox_profile_digest":"sha256:' \
      "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff" \
      '","tool_manifest_digest":"sha256:' \
      "1111111111111111111111111111111111111111111111111111111111111111" \
      '"}'.freeze

    EXPECTED_EPOCH_ID = ("ep_" + Digest::SHA256.hexdigest(KNOWN_CANONICAL)[0, 16]).freeze

    def test_known_answer
      d = descriptor
      assert_equal KNOWN_CANONICAL, Rax::CanonicalJSON.generate(d.to_h)
      assert_equal EXPECTED_EPOCH_ID, d.epoch_id
      assert_match(/\Aep_[0-9a-f]{16}\z/, d.epoch_id)
    end

    def test_each_leaf_changes_the_epoch_id
      base = descriptor
      base_id = base.epoch_id
      # Every one of the 12 leaf values: changing only that leaf gives a
      # new epoch_id (guarantee G2).
      leaves = {
        bundle_digest: "0" * 64,
        ruby_version: "4.0.8",
        ruby_platform: "aarch64-linux",
        ruby_prefix_digest: "0" * 64,
        gems_lock_digest: "0" * 64,
        prism_version: "1.8.1",
        json_version: "2.18.0",
        guest_runtime_digest: "0" * 64,
        helper_runtime_digest: "0" * 64,
        protocol: "rax/1.0",
        sandbox_profile_digest: "0" * 64,
        tool_manifest_digest: "0" * 64,
      }
      leaves.each do |leaf, value|
        changed = descriptor(leaf => value)
        refute_equal base_id, changed.epoch_id, "changing #{leaf} must change the epoch_id"
      end

      # Equal fields give the equal epoch_id (a fresh construction).
      assert_equal base_id, descriptor.epoch_id
    end

    def test_to_h_shape
      h = descriptor.to_h
      assert_equal %w[bundle guest_runtime_digest helper_runtime_digest protocol
                      sandbox_profile_digest tool_manifest_digest], h.keys
      assert_equal %w[digest ruby gems_lock_digest prism_version json_version], h["bundle"].keys
      assert_equal %w[version platform prefix_digest], h["bundle"]["ruby"].keys
      refute_includes h.keys, "epoch_id"
      h.each_value { |value| assert value.is_a?(String) || value.is_a?(Hash) }
    end

    def test_to_json_document
      d = descriptor
      doc = d.to_json_document
      assert doc.frozen?
      parsed = JSON.parse(doc)
      assert_equal d.epoch_id, parsed["epoch_id"]
      assert_equal Rax::CanonicalJSON.generate(d.to_h.merge("epoch_id" => d.epoch_id)), doc
      # The document is the canonical JSON of to_h plus the epoch_id.
      assert_includes doc, "\"epoch_id\":\"#{d.epoch_id}\""
    end

    def test_round_trip
      d = descriptor
      assert_equal d, Rax::Epoch::Descriptor.from_document(d.to_json_document)
    end

    def test_from_document_rejects_edited_epoch_id
      d = descriptor
      doc = JSON.parse(d.to_json_document)
      doc["epoch_id"] = "ep_" + "0" * 16
      assert_raises(Rax::Epoch::Mismatch) { Rax::Epoch::Descriptor.from_document(doc.to_json) }
    end

    def test_from_document_rejects_edited_field_without_new_id
      d = descriptor
      doc = JSON.parse(d.to_json_document)
      doc["protocol"] = "rax/9.9" # a valid value, but the epoch_id is stale
      assert_raises(Rax::Epoch::Mismatch) { Rax::Epoch::Descriptor.from_document(doc.to_json) }
    end

    def test_from_document_rejects_non_canonical_bytes
      d = descriptor
      # Same fields and same epoch_id, but the top-level keys are not in
      # canonical byte order: the re-serialisation check must fail.
      parsed = JSON.parse(d.to_json_document)
      last = parsed.keys.last
      moved = { last => parsed[last] }.merge(parsed.reject { |k, _| k == last })
      assert_raises(Rax::Epoch::Mismatch) do
        Rax::Epoch::Descriptor.from_document(moved.to_json)
      end
    end

    def test_from_document_rejects_malformed_documents
      cases = {
        "invalid JSON" => '{"bundle":',
        "top level is an array" => "[1,2,3]",
        "top level is a string" => '"rax/2.0"',
        "missing bundle" => '{"epoch_id":"ep_0000000000000000"}',
        "bundle is not an object" => '{"bundle":123}',
        "bundle.ruby missing" => '{"bundle":{"digest":"sha256:' + "a" * 64 + '"}}',
      }
      cases.each do |label, doc|
        assert_raises(Rax::Epoch::Mismatch, "#{label} must raise Mismatch") do
          Rax::Epoch::Descriptor.from_document(doc)
        end
      end
    end

    def test_from_document_rejects_invalid_field_values_with_argument_error
      d = descriptor
      doc = JSON.parse(d.to_json_document)

      bad_digests = {
        "uppercase hex" => "SHA256:" + "A" * 64,
        "wrong prefix" => "sha512:" + "a" * 64,
        "too short" => "sha256:" + "a" * 63,
        "too long" => "sha256:" + "a" * 65,
        "not a string (number)" => 42,
        "nil" => nil,
      }
      # Each case starts from the valid document, so the one changed field is
      # the field being rejected.
      bad_digests.each do |label, value|
        bad = doc.merge("guest_runtime_digest" => value)
        e = assert_raises(ArgumentError, "guest_runtime_digest #{label} must raise ArgumentError") do
          Rax::Epoch::Descriptor.from_document(bad.to_json)
        end
        assert_includes e.message, "guest_runtime_digest"
      end

      bad = doc.merge("protocol" => "not-a-protocol")
      e = assert_raises(ArgumentError) { Rax::Epoch::Descriptor.from_document(bad.to_json) }
      assert_includes e.message, "protocol"
    end

    # A document read with File.binread (ASCII-8BIT) holding non-ASCII UTF-8
    # bytes reads back as the same descriptor; the caller's String is left
    # as it was.
    def test_from_document_accepts_a_binary_read_document
      d = descriptor(ruby_platform: "x86_64-linux-é")
      binary = d.to_json_document.b.freeze
      assert_equal Encoding::ASCII_8BIT, binary.encoding
      back = Rax::Epoch::Descriptor.from_document(binary)
      assert_equal d, back
      assert_equal d.epoch_id, back.epoch_id
      assert_equal "x86_64-linux-é", back.bundle.ruby.platform
      assert_equal Encoding::ASCII_8BIT, binary.encoding

      unfrozen = d.to_json_document.b
      Rax::Epoch::Descriptor.from_document(unfrozen)
      assert_equal Encoding::ASCII_8BIT, unfrozen.encoding, "the caller's String must not be re-tagged"
    end

    def test_from_document_rejects_invalid_utf8_bytes
      d = descriptor(ruby_platform: "x86_64-linux-é")
      bytes = d.to_json_document.b.sub("\xC3\xA9".b, "\xC3\x28".b)
      e = assert_raises(Rax::Epoch::Mismatch) { Rax::Epoch::Descriptor.from_document(bytes) }
      assert_includes e.message, "UTF-8"
      utf8_tagged = bytes.dup.force_encoding(Encoding::UTF_8)
      assert_raises(Rax::Epoch::Mismatch) { Rax::Epoch::Descriptor.from_document(utf8_tagged) }
    end

    # Fields must be valid UTF-8 (or US-ASCII) Strings at construction, not
    # only later inside Rax::CanonicalJSON.
    def test_construction_rejects_non_utf8_strings
      latin1 = "4.0.7\xE9".dup.force_encoding(Encoding::ISO_8859_1)
      assert_raises(ArgumentError) { descriptor(ruby_version: latin1) }
      assert_raises(ArgumentError) { descriptor(ruby_platform: latin1) }
      assert_raises(ArgumentError) { descriptor(prism_version: latin1) }
      binary_digest = ("sha256:" + "a" * 64).b
      e = assert_raises(ArgumentError) do
        descriptor_with_bundle(descriptor.bundle, guest_runtime_digest: binary_digest)
      end
      assert_includes e.message, "guest_runtime_digest"
      e = assert_raises(ArgumentError) { descriptor(protocol: "rax/2.0".encode(Encoding::UTF_16LE)) }
      assert_includes e.message, "protocol"
      invalid = "x86_64-linux\xFF".dup.force_encoding(Encoding::UTF_8)
      assert_raises(ArgumentError) { descriptor(ruby_platform: invalid) }
      ascii = "rax/2.0".dup.force_encoding(Encoding::US_ASCII)
      assert_equal descriptor.epoch_id, descriptor(protocol: ascii).epoch_id
    end

    def test_construction_validation
      valid = descriptor
      assert valid.frozen?
      assert valid.bundle.frozen?
      assert valid.bundle.ruby.frozen?

      assert_valid_utf8_accepted = descriptor(ruby_version: "4.0.7-\u00e9")
      assert_equal "4.0.7-\u00e9", assert_valid_utf8_accepted.bundle.ruby.version

      invalid_digests = {
        "uppercase hex" => "sha256:" + "A" * 64,
        "wrong prefix" => "sha512:" + "a" * 64,
        "too short" => "sha256:" + "a" * 63,
        "too long" => "sha256:" + "a" * 65,
        "not a string" => 1,
        "empty" => "",
      }
      invalid_digests.each do |label, value|
        assert_raises(ArgumentError, "bundle digest #{label} must raise ArgumentError") do
          Rax::Epoch::Bundle.new(
            digest: value,
            ruby: valid_ruby,
            gems_lock_digest: "sha256:" + "c" * 64,
            prism_version: "1.9.0",
            json_version: "2.21.2"
          )
        end
      end

      [
        ["bundle is not a Bundle", lambda { descriptor_with_bundle(Object.new) }],
        ["bundle.ruby is not a Ruby", lambda do
          descriptor_with_bundle(Rax::Epoch::Bundle.new(
            digest: "sha256:" + "a" * 64,
            ruby: "4.0.7",
            gems_lock_digest: "sha256:" + "c" * 64,
            prism_version: "1.9.0",
            json_version: "2.21.2"
          ))
        end],
        ["empty version", lambda { descriptor(ruby_version: "") }],
        ["non-string version", lambda { descriptor(ruby_version: 4) }],
        ["empty platform", lambda { descriptor(ruby_platform: "") }],
        ["invalid UTF-8 version", lambda do
          descriptor(ruby_version: (+"4.0.7\xFF").force_encoding(Encoding::UTF_8))
        end],
        ["protocol without version", lambda { descriptor(protocol: "rax") }],
        ["protocol with three components", lambda { descriptor(protocol: "rax/2.0.1") }],
        ["protocol with uppercase prefix", lambda { descriptor(protocol: "Rax/2.0") }],
        ["protocol non-string", lambda { descriptor(protocol: 2) }],
      ].each do |label, build|
        assert_raises(ArgumentError, "#{label} must raise ArgumentError") { build.call }
      end
    end

    def test_members_are_frozen_copies
      version = +"4.0.7"
      d = Rax::Epoch::Descriptor.new(
        bundle: Rax::Epoch::Bundle.new(
          digest: "sha256:" + "a" * 64,
          ruby: Rax::Epoch::Bundle::Ruby.new(
            version: version, platform: "x86_64-linux", prefix_digest: "sha256:" + "b" * 64
          ),
          gems_lock_digest: "sha256:" + "c" * 64,
          prism_version: "1.9.0",
          json_version: "2.21.2"
        ),
        guest_runtime_digest: "sha256:" + "d" * 64,
        helper_runtime_digest: "sha256:" + "e" * 64,
        protocol: "rax/2.0",
        sandbox_profile_digest: "sha256:" + "f" * 64,
        tool_manifest_digest: "sha256:" + "1" * 64
      )
      assert d.bundle.ruby.version.frozen?
      refute version.frozen?, "the caller's string must not be frozen in place"
      assert_equal "4.0.7", d.bundle.ruby.version
    end

    private

    def valid_ruby
      Rax::Epoch::Bundle::Ruby.new(
        version: "4.0.7", platform: "x86_64-linux", prefix_digest: "sha256:" + "b" * 64
      )
    end

    # The fixed descriptor; any leaf may be overridden.
    def descriptor(bundle_digest: "a" * 64, ruby_version: "4.0.7", ruby_platform: "x86_64-linux",
                   ruby_prefix_digest: "b" * 64, gems_lock_digest: "c" * 64,
                   prism_version: "1.9.0", json_version: "2.21.2",
                   guest_runtime_digest: "d" * 64, helper_runtime_digest: "e" * 64,
                   protocol: "rax/2.0", sandbox_profile_digest: "f" * 64,
                   tool_manifest_digest: "1" * 64)
      descriptor_with_bundle(Rax::Epoch::Bundle.new(
        digest: "sha256:#{bundle_digest}",
        ruby: Rax::Epoch::Bundle::Ruby.new(
          version: ruby_version,
          platform: ruby_platform,
          prefix_digest: "sha256:#{ruby_prefix_digest}"
        ),
        gems_lock_digest: "sha256:#{gems_lock_digest}",
        prism_version: prism_version,
        json_version: json_version
      ), guest_runtime_digest: "sha256:#{guest_runtime_digest}",
         helper_runtime_digest: "sha256:#{helper_runtime_digest}",
         protocol: protocol,
         sandbox_profile_digest: "sha256:#{sandbox_profile_digest}",
         tool_manifest_digest: "sha256:#{tool_manifest_digest}")
    end

    def descriptor_with_bundle(bundle, guest_runtime_digest: "sha256:" + "d" * 64,
                               helper_runtime_digest: "sha256:" + "e" * 64,
                               protocol: "rax/2.0", sandbox_profile_digest: "sha256:" + "f" * 64,
                               tool_manifest_digest: "sha256:" + "1" * 64)
      Rax::Epoch::Descriptor.new(
        bundle: bundle,
        guest_runtime_digest: guest_runtime_digest,
        helper_runtime_digest: helper_runtime_digest,
        protocol: protocol,
        sandbox_profile_digest: sandbox_profile_digest,
        tool_manifest_digest: tool_manifest_digest
      )
    end
  end
end
