# frozen_string_literal: true

require "coverage"
require "json"

# Loaded with `ruby -r` into a rerun of a failing test's whole file (`rax hook post-tool`, docs/design/ruby-behind.md),
# never into RAX itself. With Coverage it keeps, for each test, the lines of the project's own code (under
# RAX_TRACE_ROOT, outside test/) that the test ran, and whether it passed; at exit it writes them as JSON to
# RAX_SPECTRUM_OUT. The lines the failing tests ran and the passing ones did not are where to look first.
if ENV["RAX_SPECTRUM_OUT"]
  Coverage.start(lines: true)
  require "minitest"

  module RaxSpectrum
    ROOT = "#{File.realpath(ENV.fetch('RAX_TRACE_ROOT'))}/".freeze
    TESTS = []

    def self.lines
      Coverage.result(stop: false, clear: true).filter_map do |path, counts|
        next unless path.start_with?(ROOT) && !path.start_with?("#{ROOT}test/", "#{ROOT}spec/", "#{ROOT}vendor/")

        rel = path.delete_prefix(ROOT)
        counts[:lines].each_with_index.filter_map { |n, i| "#{rel}:#{i + 1}" if n&.positive? }
      end.flatten
    end

    def run
      RaxSpectrum.lines
      result = super
      TESTS << { "name" => "#{self.class}##{name}", "passed" => result.passed? || result.skipped?, "lines" => RaxSpectrum.lines }
      result
    end
  end

  Minitest::Test.prepend(RaxSpectrum)
  at_exit { File.write(ENV.fetch("RAX_SPECTRUM_OUT"), JSON.generate(RaxSpectrum::TESTS)) }
end
