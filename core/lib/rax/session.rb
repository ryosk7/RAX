# frozen_string_literal: true

require "fileutils"
require "securerandom"
require "rax/journal"
require "rax/vault"

module Rax
  # Another process holds the session (design 7.1).
  class SessionLocked < StandardError; end

  # A session on disk (design 7.1): $RAX_HOME/sessions/<sid>/ with its lock,
  # journal and blobs, and its keys and anchor in the vault. The lock is an
  # flock held for the life of the object.
  class Session
    attr_reader :sid, :dir, :journal, :keys

    def self.create(home:, vault:, clock: -> { Time.now }, faults: nil)
      sid = SecureRandom.hex(8)
      vault.create_keys(sid)
      new(home: home, vault: vault, sid: sid, clock: clock, faults: faults)
    end

    # Opens an existing session: takes the lock, then checks the journal
    # against its anchor and every blob it names (design 7.5 step 1).
    def self.open(home:, vault:, sid:, clock: -> { Time.now }, faults: nil)
      raise ArgumentError, "no session #{sid}" unless File.directory?(File.join(home, "sessions", Vault.check_sid(sid)))

      session = new(home: home, vault: vault, sid: sid, clock: clock, faults: faults)
      begin
        session.journal.verify_blobs!
      rescue StandardError
        session.close
        raise
      end
      session
    end

    def initialize(home:, vault:, sid:, clock:, faults:)
      @sid = Vault.check_sid(sid)
      @dir = File.join(home, "sessions", sid)
      FileUtils.mkdir_p(@dir, mode: 0o700)
      @lock = File.open(File.join(@dir, "lock"), File::RDWR | File::CREAT, 0o600)
      unless @lock.flock(File::LOCK_EX | File::LOCK_NB)
        @lock.close
        raise SessionLocked, "session #{sid} is open in another process"
      end
      @keys = vault.keys(sid)
      begin
        @journal = Journal.open(@dir, sid: sid, keys: @keys, clock: clock, anchor: vault.anchor(sid), faults: faults)
      rescue StandardError
        @lock.close
        raise
      end
    end

    def close
      @journal&.close unless @journal&.closed?
      @lock.close unless @lock.closed?
    end
  end
end
