# frozen_string_literal: true

require "rax/session_keys"
require "rax/effect_request"
require "openssl"

module Rax
  # The keyed values of design §7.4 ("keyed values", RS MJ-14). All four are
  # keyed HMAC-SHA256 under per-session keys, so none of them is an unkeyed
  # hash: a low-entropy request (mail.send(text: "yes")) cannot be
  # brute-forced from the journal, and deleting the session's keys makes the
  # values unrecoverable (crypto-shredding).
  #
  # The values depend only on their inputs (guarantee G1): no time, no
  # randomness, no object identity. Results are frozen Strings.
  module Keyed
    # HMAC of the canonical form under K_payload: replay matching and
    # approval binding (design §7.4).
    def self.payload_mac(keys, request)
      check_keys(keys)
      check_request(request)
      hex_hmac(keys.payload, request.canonical)
    end

    # The idempotency key of a request at its logical position: "ik_" plus
    # base64url (no padding) of HMAC(K_idem, "#{turn}:#{seq}:" + canonical).
    # turn is the logical turn number and seq the effect sequence number,
    # both non-negative Integers. A retry of the same request at the same
    # position after an abort produces the same key, so the external API
    # deduplicates it; a different position or a different request produces
    # a different key (design §7.4, RV B4). The key reveals no session id,
    # turn number or content.
    def self.idem_key(keys, turn:, seq:, request:)
      check_keys(keys)
      check_position(turn)
      check_position(seq)
      check_request(request)
      data = +"#{turn}:#{seq}:"
      data << request.canonical
      ("ik_" + base64url(OpenSSL::HMAC.digest("SHA256", keys.idem, data))).freeze
    end

    # HMAC(K_digest, bytes) over the raw bytes of a code snippet, any
    # encoding, hashed as binary: tamper detection (design §7.4).
    def self.code_digest(keys, bytes)
      check_keys(keys)
      check_bytes(bytes)
      hex_hmac(keys.digest, bytes.b)
    end

    # HMAC(K_digest, plaintext) over the raw bytes of a blob's plaintext:
    # the blob's content-addressed file name (design §7.4). Shares the
    # digest key with code_digest as the design specifies; the two live in
    # different namespaces (a journal field versus a file name).
    def self.blob_name(keys, plaintext)
      check_keys(keys)
      check_bytes(plaintext)
      hex_hmac(keys.digest, plaintext.b)
    end

    def self.hex_hmac(key, data)
      OpenSSL::HMAC.digest("SHA256", key, data).unpack1("H*").freeze
    end

    # base64url without padding. The base64 gem is not used: it is a bundled
    # gem since Ruby 3.4 and absent under --disable-gems.
    def self.base64url(bytes)
      [bytes].pack("m0").tr("+/", "-_").delete("=")
    end

    # Error messages below name only the requirement, never a value
    # (guarantee G2).
    def self.check_keys(keys)
      return if keys.is_a?(SessionKeys)

      raise ArgumentError, "keys must be a Rax::SessionKeys"
    end

    def self.check_request(request)
      return if request.is_a?(EffectRequest)

      raise ArgumentError, "request must be a Rax::EffectRequest"
    end

    def self.check_position(number)
      return if number.is_a?(Integer) && number >= 0

      raise ArgumentError, "turn and seq must be non-negative Integers"
    end

    def self.check_bytes(string)
      return if string.is_a?(String)

      raise ArgumentError, "bytes must be a String"
    end
    private_class_method :hex_hmac, :base64url, :check_keys, :check_request, :check_position, :check_bytes
  end
end
