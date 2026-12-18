# frozen_string_literal: true

require "rax/audit"
require "rax/loop"
require "rax/session"
require "rax/vault"

module Rax
  # The rax command (design 7.5, 7.6):
  #
  #   rax replay SID                              replay verification
  #   rax resolve SID TURN SEQ executed|not_executed
  #
  # Sessions live in $RAX_HOME (default ~/.local/share/rax) and keys and
  # anchors in $RAX_VAULT (default $RAX_HOME/vault). Output names turns,
  # sequence numbers and fields, never values.
  module CLI
    USAGE = <<~TEXT
      usage: rax replay SID
             rax resolve SID TURN SEQ executed|not_executed
    TEXT

    def self.main(argv, out: $stdout, err: $stderr, env: ENV)
      home = env.fetch("RAX_HOME") { File.join(Dir.home, ".local", "share", "rax") }
      vault = Vault.new(env.fetch("RAX_VAULT") { File.join(home, "vault") })
      case argv
      in ["replay", sid] then replay(home, vault, sid, out)
      in ["resolve", sid, turn, seq, ("executed" | "not_executed") => outcome]
        resolve(home, vault, sid, Integer(turn, 10), Integer(seq, 10), outcome, out)
      else
        err.print(USAGE)
        2
      end
    rescue ArgumentError, SessionLocked, JournalCorrupt, JournalFailure => e
      err.puts("rax: #{e.message}")
      1
    end

    def self.replay(home, vault, sid, out)
      session = Session.open(home: home, vault: vault, sid: sid)
      report = Audit.replay(session.journal.records, session.journal.blobs, keys: session.keys)
      report.divergences.each do |d|
        out.puts("turn #{d.turn} attempt #{d.attempt}: #{d.field}: #{d.detail}")
      end
      out.puts("#{report.turns} turn(s) replayed, #{report.divergences.length} divergence(s)")
      report.divergences.empty? ? 0 : 1
    ensure
      session&.close
    end

    def self.resolve(home, vault, sid, turn, seq, outcome, out)
      session = Session.open(home: home, vault: vault, sid: sid)
      Loop.resolve(session.journal, turn: turn, seq: seq, outcome: outcome, by: "cli")
      left = Recovery.unresolved(session.journal.records).length
      out.puts("turn #{turn} seq #{seq}: #{outcome}; #{left} unresolved left")
      0
    ensure
      session&.close
    end

    private_class_method :replay, :resolve
  end
end
