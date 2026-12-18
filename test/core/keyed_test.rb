# frozen_string_literal: true

require "test_helper"
require "openssl"
require "pp"
require "stringio"
require "rax/session_keys"
require "rax/effect_request"
require "rax/keyed"

module Rax
  # Covers the acceptance criteria of the spec "Session keys, the canonical
  # effect request and its keyed values": the canonical form is resource-
  # aware and position-stable, the keyed values are keyed HMAC-SHA256 under
  # the session keys (guarantee G3), depend only on their inputs (G1), and
  # no key material appears in any printed form (G2).
  class KeyedTest < Minitest::Test
    # Fixed 32-byte binary keys for the known-answer tests. Under
    # frozen_string_literal the literals are US-ASCII, so .b gives the
    # Encoding::BINARY that SessionKeys requires.
    KEYS = SessionKeys.new(
      payload: ("\x01" * 32).b,
      idem: ("\x02" * 32).b,
      digest: ("\x03" * 32).b,
      handle: ("\x04" * 32).b,
      journal: ("\x05" * 32).b,
      blob: ("\x06" * 32).b,
      seed: ("\x07" * 32).b
    ).freeze

    PAYLOAD_KEY = ("\x01" * 32).b
    IDEM_KEY = ("\x02" * 32).b
    DIGEST_KEY = ("\x03" * 32).b

    # The canonical form of REQUEST, written out as a literal. The known-
    # answer values below are computed in these tests directly from this
    # literal and the literal keys above, so a change to the canonical form
    # is caught.
    CANONICAL = '{"args":{"body":"hello","to":"a@b.c"},"cap_kind":"tool:mail","method":"send",' \
                '"resource_id":"tool:mail","scope_digest":null}'.freeze

    REQUEST = EffectRequest.new(
      cap_kind: "tool:mail",
      resource_id: "tool:mail",
      scope_digest: nil,
      method: "send",
      args: { "to" => "a@b.c", "body" => "hello" }
    ).freeze

    def request(cap_kind: "cap:repo", resource_id: "repo:acme/app", scope_digest: nil,
                method: "get", args: { "path" => "src/main.rb" })
      EffectRequest.new(
        cap_kind: cap_kind, resource_id: resource_id, scope_digest: scope_digest,
        method: method, args: args
      )
    end

    # ------------------------------------------------------------------
    # The canonical form
    # ------------------------------------------------------------------

    def test_canonical_is_the_literal_form
      assert_equal CANONICAL, REQUEST.canonical
      assert REQUEST.canonical.frozen?
    end

    # Criterion 2: the same method and args sent to two resources of the
    # same type must never collide (design §7.4).
    def test_resource_aware
      app = request(resource_id: "repo:acme/app")
      web = request(resource_id: "repo:acme/web")
      refute_equal Keyed.payload_mac(KEYS, app), Keyed.payload_mac(KEYS, web)
      refute_equal Keyed.idem_key(KEYS, turn: 1, seq: 2, request: app),
                   Keyed.idem_key(KEYS, turn: 1, seq: 2, request: web)
    end

    # Criterion 3: the same position and the same request, built with a
    # different hash insertion order, give equal values.
    def test_argument_insertion_order_does_not_matter
      a = EffectRequest.new(cap_kind: "tool:mail", resource_id: "tool:mail", scope_digest: nil,
                            method: "send", args: { "to" => "a@b.c", "body" => "hello" })
      b = EffectRequest.new(cap_kind: "tool:mail", resource_id: "tool:mail", scope_digest: nil,
                            method: "send", args: { "body" => "hello", "to" => "a@b.c" })
      assert_equal a.canonical, b.canonical
      assert_equal Keyed.payload_mac(KEYS, a), Keyed.payload_mac(KEYS, b)
      assert_equal Keyed.idem_key(KEYS, turn: 7, seq: 3, request: a),
                   Keyed.idem_key(KEYS, turn: 7, seq: 3, request: b)
    end

    # Criterion 3: a different position or a different request gives a
    # different idem key.
    def test_different_positions_and_requests_differ
      base = request
      other_seq = Keyed.idem_key(KEYS, turn: 0, seq: 1, request: base)
      other_turn = Keyed.idem_key(KEYS, turn: 1, seq: 0, request: base)
      other_args = Keyed.idem_key(KEYS, turn: 0, seq: 0, request: request(args: { "path" => "other" }))
      other_scope = Keyed.idem_key(KEYS, turn: 0, seq: 0, request: request(scope_digest: "s" * 64))
      other_method = Keyed.idem_key(KEYS, turn: 0, seq: 0, request: request(method: "delete"))
      base_key = Keyed.idem_key(KEYS, turn: 0, seq: 0, request: base)
      [other_seq, other_turn, other_args, other_scope, other_method].each do |key|
        refute_equal base_key, key
      end
    end

    # ------------------------------------------------------------------
    # Keying and determinism
    # ------------------------------------------------------------------

    # Criterion 4 (G3): with different session keys, every value differs.
    def test_values_differ_with_different_keys
      other = SessionKeys.generate
      refute_equal Keyed.payload_mac(KEYS, REQUEST), Keyed.payload_mac(other, REQUEST)
      refute_equal Keyed.idem_key(KEYS, turn: 1, seq: 1, request: REQUEST),
                   Keyed.idem_key(other, turn: 1, seq: 1, request: REQUEST)
      refute_equal Keyed.code_digest(KEYS, "snippet".b), Keyed.code_digest(other, "snippet".b)
      refute_equal Keyed.blob_name(KEYS, "plaintext".b), Keyed.blob_name(other, "plaintext".b)
    end

    # G1: the values depend only on their inputs; repeated calls are equal.
    def test_deterministic
      same = EffectRequest.new(cap_kind: "tool:mail", resource_id: "tool:mail", scope_digest: nil,
                               method: "send", args: { "to" => "a@b.c", "body" => "hello" })
      assert_equal Keyed.payload_mac(KEYS, REQUEST), Keyed.payload_mac(KEYS, same)
      assert_equal Keyed.idem_key(KEYS, turn: 2, seq: 9, request: REQUEST),
                   Keyed.idem_key(KEYS, turn: 2, seq: 9, request: REQUEST)
      assert_equal Keyed.code_digest(KEYS, "def x".b), Keyed.code_digest(KEYS, "def x".b.dup)
      assert_equal Keyed.blob_name(KEYS, "data".b), Keyed.blob_name(KEYS, "data".b.dup)
    end

    # Criterion 5: known answers, computed in this test independently of
    # the implementation, from the literal canonical form and the literal
    # keys (not from request.canonical).
    def test_known_answer_payload_mac
      expected = OpenSSL::HMAC.hexdigest("SHA256", PAYLOAD_KEY, CANONICAL)
      assert_equal expected, Keyed.payload_mac(KEYS, REQUEST)
    end

    def test_known_answer_idem_key
      for_turn_seq = lambda do |turn, seq|
        mac = OpenSSL::HMAC.digest("SHA256", IDEM_KEY, "#{turn}:#{seq}:#{CANONICAL}")
        "ik_" + [mac].pack("m0").tr("+/", "-_").delete("=")
      end
      assert_equal for_turn_seq.call(0, 0), Keyed.idem_key(KEYS, turn: 0, seq: 0, request: REQUEST)
      assert_equal for_turn_seq.call(3, 5), Keyed.idem_key(KEYS, turn: 3, seq: 5, request: REQUEST)
    end

    # Each use of K_digest carries its own label (design §7.4).
    def test_known_answer_code_digest_and_blob_name
      snippet = "def tool\n  1\nend".b
      assert_equal OpenSSL::HMAC.hexdigest("SHA256", DIGEST_KEY, "code:".b + snippet),
                   Keyed.code_digest(KEYS, snippet)
      plaintext = "the plaintext bytes".b
      assert_equal OpenSSL::HMAC.hexdigest("SHA256", DIGEST_KEY, "blob:".b + plaintext),
                   Keyed.blob_name(KEYS, plaintext)
    end

    def test_known_answer_output_digest_and_observation_tag
      bytes = "got: buy milk\n".b
      assert_equal OpenSSL::HMAC.hexdigest("SHA256", DIGEST_KEY, "out:".b + bytes),
                   Keyed.output_digest(KEYS, bytes)
      mac = OpenSSL::HMAC.digest("SHA256", DIGEST_KEY, "obs:5:2")
      assert_equal [mac].pack("m0").tr("+/", "-_").delete("=")[0, 8],
                   Keyed.observation_tag(KEYS, turn: 5, attempt: 2)
      assert Keyed.observation_tag(KEYS, turn: 5, attempt: 2).frozen?
      refute_equal Keyed.observation_tag(KEYS, turn: 5, attempt: 1),
                   Keyed.observation_tag(KEYS, turn: 5, attempt: 2)
    end

    # The same bytes under different labels never give the same value.
    def test_digest_labels_separate_the_kinds
      bytes = "puts 1".b
      values = [Keyed.code_digest(KEYS, bytes), Keyed.blob_name(KEYS, bytes), Keyed.output_digest(KEYS, bytes)]
      assert_equal 3, values.uniq.length
    end

    # Criterion 6: shape of the idem key, for a position with digits in it.
    def test_idem_key_shape
      assert_match(/\Aik_[A-Za-z0-9_-]{43}\z/, Keyed.idem_key(KEYS, turn: 123456, seq: 7, request: REQUEST))
      assert Keyed.idem_key(KEYS, turn: 0, seq: 0, request: REQUEST).frozen?
      # hex forms are frozen too
      assert Keyed.payload_mac(KEYS, REQUEST).frozen?
      assert Keyed.code_digest(KEYS, "x".b).frozen?
      assert Keyed.blob_name(KEYS, "x".b).frozen?
    end

    # ------------------------------------------------------------------
    # G2: no key material in any printed form
    # ------------------------------------------------------------------

    def test_session_keys_never_print_material
      keys = SessionKeys.generate
      io = StringIO.new
      PP.pp(keys, io)
      printed = [keys.inspect, keys.to_s, keys.pretty_inspect, io.string]
      assert_equal "#<Rax::SessionKeys [REDACTED]>", keys.inspect
      assert_equal keys.inspect, keys.to_s
      printed.each do |text|
        assert_includes text, "REDACTED"
        keys.to_h.values.each do |member|
          # refute with a fixed message: a failing refute_includes would
          # print the key material itself (guarantee G2)
          refute text.b.include?(member), "raw key material appeared in a printed form"
          refute text.include?(member.unpack1("H*")), "hex key material appeared in a printed form"
        end
      end
    end

    def test_generate
      keys = SessionKeys.generate
      assert keys.is_a?(SessionKeys)
      members = keys.to_h.values
      assert_equal 7, members.uniq.length
      members.each do |member|
        assert_equal 32, member.bytesize
        assert_equal Encoding::BINARY, member.encoding
        assert member.frozen?
      end
      # to_h is deliberately left as Data#to_h: the Vault needs the material.
      assert_equal(
        { payload: keys.payload, idem: keys.idem, digest: keys.digest,
          handle: keys.handle, journal: keys.journal, blob: keys.blob, seed: keys.seed },
        keys.to_h
      )
    end

    def test_session_keys_construction_validation
      good = {
        payload: ("\x01" * 32).b,
        idem: ("\x02" * 32).b,
        digest: ("\x03" * 32).b,
        handle: ("\x04" * 32).b,
        journal: ("\x05" * 32).b,
        blob: ("\x06" * 32).b,
        seed: ("\x07" * 32).b
      }
      assert_raises(ArgumentError) { SessionKeys.new(**good.merge(payload: ("\x01" * 31).b)) }
      assert_raises(ArgumentError) { SessionKeys.new(**good.merge(payload: ("\x01" * 33).b)) }
      assert_raises(ArgumentError) { SessionKeys.new(**good.merge(payload: nil)) }
      assert_raises(ArgumentError) { SessionKeys.new(**good.merge(payload: 42)) }
      # 32 bytes, but not Encoding::BINARY
      assert_raises(ArgumentError) { SessionKeys.new(**good.merge(payload: "a" * 32)) }
      # duplicate members
      dup = good.merge(idem: good[:payload])
      assert_raises(ArgumentError) { SessionKeys.new(**dup) }

      keys = SessionKeys.new(**good)
      assert keys.frozen?
      keys.to_h.values.each do |member|
        assert member.frozen?
        assert_equal Encoding::BINARY, member.encoding
      end
      # the caller's Strings are stored as frozen copies, not frozen in place
      unfrozen = ("\x08" * 32).b
      SessionKeys.new(**good.merge(seed: unfrozen))
      refute unfrozen.frozen?
    end

    # ------------------------------------------------------------------
    # EffectRequest
    # ------------------------------------------------------------------

    def test_effect_request_rejects_bad_members
      base = { cap_kind: "cap:repo", resource_id: "repo:acme/app", scope_digest: nil,
               method: "get", args: { "path" => "src/main.rb" } }
      assert_raises(ArgumentError) { EffectRequest.new(**base.merge(cap_kind: "")) }
      assert_raises(ArgumentError) { EffectRequest.new(**base.merge(cap_kind: nil)) }
      assert_raises(ArgumentError) { EffectRequest.new(**base.merge(resource_id: "")) }
      assert_raises(ArgumentError) { EffectRequest.new(**base.merge(method: "")) }
      assert_raises(ArgumentError) { EffectRequest.new(**base.merge(method: 1)) }
      assert_raises(ArgumentError) { EffectRequest.new(**base.merge(scope_digest: 0)) }
      assert_raises(ArgumentError) { EffectRequest.new(**base.merge(args: ["not", "a", "hash"])) }
      # args must be canonicalisable: no Symbol keys, no non-canonical numbers
      assert_raises(Rax::CanonicalJSON::Error) do
        EffectRequest.new(**base.merge(args: { path: "x" }))
      end
      assert_raises(Rax::CanonicalJSON::Error) do
        EffectRequest.new(**base.merge(args: { "big" => 2**64 }))
      end
      # a non-UTF-8 member is rejected at construction, not in #canonical
      assert_raises(Rax::CanonicalJSON::Error) { EffectRequest.new(**base.merge(cap_kind: "cap:repo".b)) }
      assert_raises(Rax::CanonicalJSON::Error) { EffectRequest.new(**base.merge(resource_id: "repo:acme/app".b)) }
      assert_raises(Rax::CanonicalJSON::Error) { EffectRequest.new(**base.merge(scope_digest: ("s" * 64).b)) }
      assert_raises(Rax::CanonicalJSON::Error) { EffectRequest.new(**base.merge(method: "get".b)) }
      # 0xFF is never valid in UTF-8
      assert_raises(Rax::CanonicalJSON::Error) do
        EffectRequest.new(**base.merge(resource_id: +"repo:\xFF"))
      end
      # a String scope_digest is accepted
      EffectRequest.new(**base.merge(scope_digest: "s" * 64))
      # equal keys in a compare_by_identity args Hash are rejected, not
      # merged silently by the copy
      identity = {}.compare_by_identity
      identity[+"path"] = "a"
      identity[+"path"] = "b"
      assert_raises(Rax::CanonicalJSON::Error) { EffectRequest.new(**base.merge(args: identity)) }
      nested = { "outer" => identity }
      assert_raises(Rax::CanonicalJSON::Error) { EffectRequest.new(**base.merge(args: nested)) }
    end

    def test_effect_request_is_deeply_frozen
      # The caller's Strings are mutable (the + idiom); frozen literals
      # alone would not prove the request copied anything.
      cap_kind = +"cap:repo"
      resource_id = +"repo:acme/app"
      scope_digest = +("s" * 64)
      method_name = +"get"
      args = { "path" => +"src/main.rb", "meta" => { "n" => +"x" }, "list" => [+"y"] }
      request = EffectRequest.new(cap_kind: cap_kind, resource_id: resource_id,
                                  scope_digest: scope_digest, method: method_name, args: args)
      assert request.frozen?
      [request.cap_kind, request.resource_id, request.scope_digest, request.method,
       request.args, request.args["path"], request.args["meta"],
       request.args["meta"]["n"], request.args["list"], request.args["list"].first].each do |value|
        assert value.frozen?, "a member is not frozen: #{value.class}"
      end
      mac_before = Keyed.payload_mac(KEYS, request)
      idem_before = Keyed.idem_key(KEYS, turn: 1, seq: 2, request: request)
      # mutating the caller's Strings and args after construction must not
      # change the request or its keyed values
      cap_kind.replace("cap:other")
      resource_id.replace("repo:acme/web")
      scope_digest.replace("t" * 64)
      method_name.replace("delete")
      args["path"].replace("changed")
      args["meta"]["n"].replace("z")
      args["list"].first.replace("w")
      assert_equal "cap:repo", request.cap_kind
      assert_equal "repo:acme/app", request.resource_id
      assert_equal "s" * 64, request.scope_digest
      assert_equal "get", request.method
      assert_equal({ "path" => "src/main.rb", "meta" => { "n" => "x" }, "list" => ["y"] },
                   request.args)
      assert_equal request.canonical,
                   EffectRequest.new(cap_kind: "cap:repo", resource_id: "repo:acme/app",
                                     scope_digest: "s" * 64, method: "get",
                                     args: { "path" => "src/main.rb", "meta" => { "n" => "x" },
                                             "list" => ["y"] }).canonical
      assert_equal mac_before, Keyed.payload_mac(KEYS, request)
      assert_equal idem_before, Keyed.idem_key(KEYS, turn: 1, seq: 2, request: request)
    end

    # ------------------------------------------------------------------
    # Keyed argument checking
    # ------------------------------------------------------------------

    def test_keyed_rejects_bad_arguments
      assert_raises(ArgumentError) { Keyed.payload_mac(nil, REQUEST) }
      assert_raises(ArgumentError) { Keyed.payload_mac(SessionKeys.generate, nil) }
      assert_raises(ArgumentError) { Keyed.idem_key(KEYS, turn: -1, seq: 0, request: REQUEST) }
      assert_raises(ArgumentError) { Keyed.idem_key(KEYS, turn: 0, seq: 1.5, request: REQUEST) }
      assert_raises(ArgumentError) { Keyed.idem_key(KEYS, turn: "0", seq: 0, request: REQUEST) }
      assert_raises(ArgumentError) { Keyed.code_digest(KEYS, nil) }
      assert_raises(ArgumentError) { Keyed.blob_name(KEYS, 42) }
      assert_raises(ArgumentError) { Keyed.output_digest(KEYS, nil) }
      assert_raises(ArgumentError) { Keyed.observation_tag(KEYS, turn: -1, attempt: 1) }
      assert_raises(ArgumentError) { Keyed.observation_tag(KEYS, turn: 1, attempt: "1") }
    end
  end
end
