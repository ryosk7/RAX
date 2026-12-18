# frozen_string_literal: true

module Rax
  module Script
    # Errors of RAX Script (design 5.5). The Ruby exceptions below are
    # internal to the interpreter: a snippet only ever sees ErrorValue.

    # A Ruby-like error raised in a snippet; the snippet can rescue it.
    # rax_class is the name the snippet sees ("NameError", "Rax::Denied").
    # It is not a StandardError, so host code never rescues it by accident.
    class RaxError < Exception # rubocop:disable Lint/InheritException
      attr_reader :rax_class, :line, :suggestions

      def initialize(rax_class, message, line: nil, suggestions: [])
        super(message)
        @rax_class = rax_class
        @line = line
        @suggestions = suggestions
      end

      def with_line(line)
        @line ||= line
        self
      end
    end

    # Errors that end the turn and that no snippet can rescue.
    class Fatal < Exception # rubocop:disable Lint/InheritException
      attr_reader :line, :detail

      # detail, when given, replaces the source excerpt in the rendered text.
      def initialize(message, line: nil, detail: nil)
        super(message)
        @line = line
        @detail = detail
      end

      def with_line(line)
        @line ||= line
        self
      end
    end

    # A node, constant or construct outside the subset, found before the
    # snippet runs (design 5.1).
    class Unsupported < Fatal; end

    # The snippet does not parse.
    class SyntaxError < Fatal; end

    # A deterministic budget was exceeded (design 5.6).
    class BudgetExceeded < Fatal; end

    # A bug in RAX: fail closed (design 5.2).
    class InternalError < Fatal; end

    # break, next and return travel as these; never seen by a snippet.
    class ControlFlow < Exception # rubocop:disable Lint/InheritException
      attr_reader :value

      def initialize(value)
        super()
        @value = value
      end
    end

    class BreakSignal < ControlFlow; end
    class NextSignal < ControlFlow; end
    class ReturnSignal < ControlFlow; end
    # finish!(answer): the task is done (design 6.2).
    class FinishSignal < ControlFlow; end

    # A function defined by def (design 5.2, 5.3): its name, the signature
    # shown in change lists and its source text, which is parsed and checked
    # again when it is called, so a restored snapshot cannot define anything
    # the parser would refuse.
    Func = Data.define(:name, :signature, :source) do
      def inspect
        "#<Func #{signature}>"
      end

      alias_method :to_s, :inspect
    end

    # A granted capability as a RAX value (design 5.2, 5.4): its name and
    # the effect target it performs on. It holds no adapter or credential;
    # printing it shows only its name.
    Cap = Data.define(:name, :target) do
      def inspect
        "#<Cap #{name}>"
      end

      alias_method :to_s, :inspect
    end

    # An error as a RAX value, bound by `rescue => e` (design 5.2).
    ErrorValue = Data.define(:class_name, :message) do
      # Both are valid, frozen UTF-8 (constant names come as US-ASCII and
      # Ruby messages in any encoding), so the value is a RAX value.
      def initialize(class_name:, message:)
        utf8 = ->(text) { text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("?").freeze }
        super(class_name: utf8.call(class_name), message: utf8.call(message))
      end

      def inspect
        "#<#{class_name}: #{message}>"
      end

      def to_s
        message
      end
    end

    # The error classes a snippet can name, with their parents, as in Ruby.
    ERROR_CLASSES = {
      "Exception" => nil,
      "StandardError" => "Exception",
      "RuntimeError" => "StandardError",
      "FrozenError" => "RuntimeError",
      "NameError" => "StandardError",
      "NoMethodError" => "NameError",
      "ArgumentError" => "StandardError",
      "TypeError" => "StandardError",
      "ZeroDivisionError" => "StandardError",
      "RangeError" => "StandardError",
      "FloatDomainError" => "RangeError",
      "IndexError" => "StandardError",
      "KeyError" => "IndexError",
      "StopIteration" => "IndexError",
      "EncodingError" => "StandardError",
      "Rax::Denied" => "StandardError",
      "Rax::EffectError" => "StandardError",
    }.freeze

    def self.error_class_match?(name, pattern)
      while name
        return true if name == pattern

        name = ERROR_CLASSES[name]
      end
      false
    end

    # The RAX error for a Ruby exception a core method raised: the nearest
    # ancestor the snippet can name.
    def self.rax_error_for(exception)
      name = exception.class.ancestors.lazy.map(&:name).find { |n| ERROR_CLASSES.key?(n) } || "StandardError"
      message = Render.truncate(exception.message).gsub("Rax::Script::ErrorValue", "an error value")
      RaxError.new(name, message)
    end

    # Text for the LLM, in Ruby's wording (design 5.5).
    module Render
      MAX_MESSAGE_BYTES = 2000

      def self.truncate(message)
        text = message.to_s.dup.force_encoding(Encoding::UTF_8).scrub
        text.bytesize > MAX_MESSAGE_BYTES ? "#{text.byteslice(0, MAX_MESSAGE_BYTES).scrub("")}..." : text
      end

      def self.error(source, error)
        kind =
          case error
          when RaxError then error.rax_class
          else error.class.name.split("::").last
          end
        text = +"snippet:#{error.line || "?"}: #{truncate(error.message)} (#{kind})"
        excerpt = error.is_a?(Fatal) && error.detail ? error.detail : excerpt(source, error.line)
        text << "\n" << excerpt if excerpt
        if error.is_a?(RaxError) && !error.suggestions.empty?
          text << "\nDid you mean?  " << error.suggestions.join("\n               ")
        end
        text
      end

      def self.excerpt(source, line)
        return unless line

        content = source.lines[line - 1]
        return unless content

        "  #{line} | #{truncate(content.chomp)}"
      end
    end
  end
end
