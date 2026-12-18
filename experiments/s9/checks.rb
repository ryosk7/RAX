# frozen_string_literal: true

module S9
  # The oracle: the task's checks over the final world and answer. Each
  # check gives [passed, description].
  module Checks
    def self.run(task, world, answer)
      initial = task.fetch("files", {})
      task.fetch("checks").map do |check|
        kind, arg = check.first
        [passed?(kind, arg, world, answer.to_s, initial), "#{kind} #{arg.inspect[0, 120]}"]
      end
    end

    def self.passed?(kind, arg, world, answer, initial)
      case kind
      when "file_equals" then world.files[arg["path"]]&.rstrip == arg["text"].rstrip
      when "file_contains" then (text = world.files[arg["path"]]) && arg["all"].all? { |s| text.include?(s) }
      when "file_absent" then !world.files.key?(arg)
      when "files_unchanged" then arg.all? { |path| world.files[path] == initial[path] }
      when "notes_equal" then world.notes == arg
      when "notes_include" then arg.all? { |s| world.notes.include?(s) }
      when "mail_count" then world.mail.length == arg
      when "mail_sent"
        world.mail.any? do |mail|
          (arg["to"].nil? || mail["to"] == arg["to"]) &&
            (arg["subject_contains"].nil? || mail["subject"].to_s.include?(arg["subject_contains"])) &&
            Array(arg["body_contains"]).all? { |s| mail["body"].to_s.include?(s) }
        end
      when "answer_contains" then arg.all? { |s| answer.downcase.include?(s.downcase) }
      else raise ArgumentError, "unknown check #{kind}"
      end
    end
  end
end
