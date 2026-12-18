# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

module Rax
  # The core's module boundary, checked in a fresh process because this test
  # process may have loaded other libraries.
  class BoundaryTest < Minitest::Test
    CORE_LIB = File.expand_path("../../core/lib", __dir__)

    def core_files
      files = Dir[File.join(CORE_LIB, "**", "*.rb")].sort
      assert files.length >= 7, "expected the core's files under #{CORE_LIB}"
      files
    end

    # D-0007: no provider API client. The model adapters speak HTTP through
    # Rax::HTTPTransport; no provider SDK or multi-provider library is loaded.
    def test_loading_the_core_loads_no_provider_sdk
      script = <<~'EOS'
        ARGV.each { |file| require file }
        sdk = /anthropic|openai|ruby_llm|langchain|faraday|httpx|gemini/i
        puts $LOADED_FEATURES.reject { |f| f.start_with?(ENV.fetch("RAX_CORE_LIB")) }.grep(sdk)
        puts Gem.loaded_specs.keys.grep(sdk) if defined?(Gem)
      EOS
      out, err, status = Open3.capture3({ "RAX_CORE_LIB" => CORE_LIB }, RbConfig.ruby, "-I", CORE_LIB, "-e", script,
                                        *core_files)
      assert status.success?, "loading the core failed: #{err}"
      assert_equal "", out, "the core must not load a provider SDK"
    end

    # D-0008: the LLM's Ruby is never evaluated as Ruby. The core contains no
    # call to the evaluating or reflective-dispatch methods (design 5.1); the
    # interpreter calls core methods through bind_call tables instead.
    FORBIDDEN = /\b(?:eval|instance_eval|class_eval|module_eval|instance_exec|class_exec|send|__send__|public_send|
                   define_method|const_get|binding)\b/x

    def test_the_core_has_no_eval_or_reflective_dispatch
      offenders = core_files.flat_map do |file|
        File.readlines(file).each_with_index.filter_map do |line, i|
          code = line.sub(/#.*/, "")
          "#{File.basename(file)}:#{i + 1}: #{line.strip}" if code.match?(FORBIDDEN)
        end
      end
      assert_empty offenders
    end

    # D-0008: Ruby is pinned to 4.0.10; the default gems the core relies on
    # are those of that release. A change here is a deliberate re-pin.
    STDLIB_VERSIONS = { "json" => "2.18.3", "prism" => "1.8.2" }.freeze

    def test_default_gem_versions_match_the_pin
      script = "require 'json'; require 'prism'; puts JSON::VERSION, Prism::VERSION"
      out, err, status = Open3.capture3(RbConfig.ruby, "--disable-gems", "-e", script)
      assert status.success?, err
      assert_equal STDLIB_VERSIONS.values, out.lines.map(&:chomp)
    end
  end
end
