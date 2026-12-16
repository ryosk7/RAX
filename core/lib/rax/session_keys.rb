# frozen_string_literal: true

require "securerandom"

module Rax
  # Per-session secret keys (design §4.10, the Vault's keys, and §7.4,
  # K_payload). Every member is a 32-byte binary String, frozen; the members
  # must be pairwise distinct, because each derives a different family of
  # keyed values and they must stay independent.
  #
  # Member names: +payload+ is K_payload of §7.4; +journal+ is the journal
  # HMAC key that §4.10 lists as +hmac+; the remaining names match §4.10
  # verbatim. Keys are shredded (deleted) with the session, so the keyed
  # values built from them become unrecoverable (crypto-shredding).
  SessionKeys = Data.define(:payload, :idem, :digest, :handle, :journal, :blob, :seed) do
    # Fresh, cryptographically random keys.
    def self.generate
      new(
        payload: SecureRandom.random_bytes(32),
        idem: SecureRandom.random_bytes(32),
        digest: SecureRandom.random_bytes(32),
        handle: SecureRandom.random_bytes(32),
        journal: SecureRandom.random_bytes(32),
        blob: SecureRandom.random_bytes(32),
        seed: SecureRandom.random_bytes(32),
      )
    end

    # Validates the members and stores them frozen (a frozen copy, so the
    # caller's Strings are never modified in place). Non-binary encodings are
    # rejected: members must already be Encoding::BINARY.
    def initialize(payload:, idem:, digest:, handle:, journal:, blob:, seed:)
      members = [payload, idem, digest, handle, journal, blob, seed]
      unless members.all? do |member|
        member.is_a?(String) && member.encoding == Encoding::BINARY && member.bytesize == 32
      end
        raise ArgumentError, "SessionKeys members must be 32-byte binary Strings (Encoding::BINARY)"
      end
      if members.uniq.length < members.length
        raise ArgumentError, "SessionKeys members must be pairwise distinct"
      end
      super(
        payload: frozen_copy(payload),
        idem: frozen_copy(idem),
        digest: frozen_copy(digest),
        handle: frozen_copy(handle),
        journal: frozen_copy(journal),
        blob: frozen_copy(blob),
        seed: frozen_copy(seed),
      )
      freeze
    end

    # Key material must never appear in any printed form (guarantee G2):
    # inspect, to_s and pretty_print (which the pp library uses instead of
    # walking the Data members) all print the same redacted text. to_h is
    # deliberately left as Data#to_h: the Vault needs the material.
    def inspect
      "#<Rax::SessionKeys [REDACTED]>"
    end
    alias to_s inspect

    def pretty_print(q)
      q.text(inspect)
    end

    private

    # A frozen copy, so the caller's String is never frozen in place.
    def frozen_copy(string)
      string.frozen? ? string : string.dup.freeze
    end
  end
end
