# frozen_string_literal: true

module RWS
  # What rws writes to a terminal: text that came from the guest or the
  # model can carry escape sequences that move the cursor, rewrite earlier
  # lines or change the title, so every byte goes through Terminal.sanitize;
  # the only escape rws writes itself is RESET.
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
  end
end
