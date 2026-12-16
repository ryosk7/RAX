# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

module Rax
  # The core's module boundary (AGENTS.md, design §7.9): version-dependent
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
  end
end
