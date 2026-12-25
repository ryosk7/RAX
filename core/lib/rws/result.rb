# frozen_string_literal: true

module RWS
  # What one evaluation in a project's session gives back: data only. Turning it into text for a person or a
  # model is the caller's work. Every string in it came from the guest or describes it, and is data.
  #
  # status is "ok", "error" or "timeout" for a turn that ran; "killed" when a limit stopped the guest (limit names
  # it, previous is the turn the session went back to); "not_run" when the code did not parse (message is the
  # parser's text); "unavailable" when no guest could run it (message says why). value is the guest's description
  # of the last expression ("text", "class", "size", "truncated"); error the exception ("class", "message",
  # "frames", "caret"). notes are what happened in the session around the turn, in order; restart_notes are those of
  # the guest started after a kill.
  Result = Data.define(:turn, :status, :value, :error, :stdout, :stderr, :dropped, :background, :changes, :losses,
                       :warnings, :ms, :limit, :previous, :message, :notes, :restart_notes)

  class Result
    # One thing that happened in the session around a turn. kind and detail:
    #   ephemeral         nil: another host owns the session, nothing of this one is kept
    #   knowledge_loaded  the .rws files loaded, by name
    #   knowledge_failed  "where: error" for a .rws file that did not load
    #   knowledge_stopped why loading .rws was stopped
    #   restored          the restore: "turns", "methods", "modules", "values", "ms", "failed", "losses"
    #   image_missing     the turn whose image is missing
    #   written           what the turn did to the project's files: "files" ("path", "kind", "added", "removed", "text"
    #                     each), "groups" of like changes ("from" and "to" of one line, "places", "files", the first "at"),
    #                     and how many places "more" there are
    #   stale             values the turn read that are older than a file they came from: "name", "files", "more" each
    #   restart_failed    why the guest could not be started again
    Note = Data.define(:kind, :detail) do
      def to_json_object = { "kind" => kind.to_s, "detail" => detail }
      def self.from_json_object(hash) = new(kind: hash["kind"].to_s.to_sym, detail: hash["detail"])
    end

    def initialize(status:, turn: nil, value: nil, error: nil, stdout: "", stderr: "", dropped: 0, background: nil,
                   changes: {}, losses: [], warnings: [], ms: {}, limit: nil, previous: nil, message: nil, notes: [],
                   restart_notes: [])
      super
    end

    def ok? = status == "ok"
    def failed? = !ok?

    # A JSON object, and back.
    def to_json_object
      to_h.transform_keys(&:to_s).merge("notes" => notes.map(&:to_json_object),
                                        "restart_notes" => restart_notes.map(&:to_json_object))
    end

    def self.from_json_object(hash)
      fields = members.to_h { [_1, hash[_1.to_s]] }.compact
      fields[:notes] = Array(hash["notes"]).map { Note.from_json_object(_1) }
      fields[:restart_notes] = Array(hash["restart_notes"]).map { Note.from_json_object(_1) }
      new(**fields)
    end
  end
end
