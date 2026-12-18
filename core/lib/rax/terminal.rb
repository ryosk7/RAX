# frozen_string_literal: true

require "rax/script"

module Rax
  # What RAX writes to a terminal (design 8): text that came from a snippet,
  # a tool or the model can carry escape sequences that move the cursor,
  # rewrite earlier lines or change the title, so every byte goes through
  # Terminal.sanitize; the only escape RAX writes itself is the reset that
  # starts every prompt.
  module Terminal
    RESET = "\e[0m"
    # C0 controls except tab and newline, DEL, C1 controls, and the Unicode
    # bidirectional and invisible format characters that reorder or hide text.
    UNSAFE = /[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff]/

    def self.sanitize(text)
      text = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("?")
      text.gsub(UNSAFE) do |char|
        case char
        when "\e" then "\\e"
        when "\r" then "\\r"
        else format("\\u{%x}", char.ord)
        end
      end
    end

    # Asks the person about each effect the policy marks ask (design 8):
    # prints the request, sanitized, and reads y or n (with an optional
    # comment: "n too risky"). Anything but y or yes denies.
    class Approver
      MAX_ARGS_BYTES = 2_000

      def initialize(input: $stdin, output: $stdout)
        @input = input
        @output = output
      end

      def call(effect, payload_mac)
        args = Script::Display.inspect(effect.args, max_bytes: MAX_ARGS_BYTES, truncate: true)
        target = effect.target.delete_prefix("tool:")
        @output.write(RESET)
        write("RAX asks: #{target}.#{effect.method}\n")
        write("  arguments: #{args}\n")
        write("  request: #{payload_mac.to_s[0, 12]}\n")
        write("Allow? [y/N] ")
        @output.flush
        # The first word decides; the rest is a comment. An answer that does
        # not start with y, yes, n or no denies, and all of it is the comment.
        answer = @input.gets.to_s.strip
        word, rest = answer.split(/\s+/, 2)
        verdict = word.to_s.match?(/\A(y|yes)\z/i) ? :allow : :deny
        comment = word.to_s.match?(/\A(y|yes|n|no)\z/i) ? rest.to_s : answer
        comment.empty? ? verdict : [verdict, comment]
      end

      private

      def write(text)
        @output.write(Terminal.sanitize(text))
      end
    end
  end
end
