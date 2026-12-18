# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

module Rax
  # The core's module boundary (AGENTS.md, design §4.5): version-dependent
  # parsing runs in the epoch-pinned helper, never in the core, so loading
  # every core file must not load Prism. Checked in a fresh process, since
  # this test process may have loaded Prism for other reasons.
  class BoundaryTest < Minitest::Test
    CORE_LIB = File.expand_path("../../core/lib", __dir__)

    def test_loading_the_core_does_not_load_prism
      files = Dir[File.join(CORE_LIB, "**", "*.rb")].sort
      assert files.length >= 7, "expected the core's files under #{CORE_LIB}"
      script = <<~'EOS'
        ARGV.each { |file| require file }
        puts $LOADED_FEATURES.grep(%r{/prism(/|\.rb|\.so)})
        puts "defined" if defined?(::Prism)
      EOS
      out, err, status = Open3.capture3(RbConfig.ruby, "-I", CORE_LIB, "-e", script, *files)
      assert status.success?, "loading the core failed: #{err}"
      assert_equal "", out, "the core must not load Prism"
    end

    # D-0003: the provider adapters call the HTTP API with Net::HTTP; no
    # provider SDK or multi-provider library is loaded by the core.
    def test_loading_the_core_loads_no_provider_sdk
      files = Dir[File.join(CORE_LIB, "**", "*.rb")].sort
      script = <<~'EOS'
        ARGV.each { |file| require file }
        sdk = /anthropic|openai|ruby_llm|langchain|faraday|httpx|gemini/i
        puts $LOADED_FEATURES.reject { |f| f.start_with?(ENV.fetch("RAX_CORE_LIB")) }.grep(sdk)
        puts Gem.loaded_specs.keys.grep(sdk) if defined?(Gem)
      EOS
      out, err, status = Open3.capture3({ "RAX_CORE_LIB" => CORE_LIB }, RbConfig.ruby, "-I", CORE_LIB, "-e", script, *files)
      assert status.success?, "loading the core failed: #{err}"
      assert_equal "", out, "the core must not load a provider SDK"
      assert files.any? { |f| f.end_with?("provider/anthropic.rb") }, "the adapter is among the files loaded"
    end
  end
end
