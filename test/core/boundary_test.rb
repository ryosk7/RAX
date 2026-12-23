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
      assert files.length >= 5, "expected the core's files under #{CORE_LIB}"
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

    # The host never evaluates or reflectively dispatches anything: what the
    # guest produces is data (design 3.2, 11 T5). The guest's driver, which
    # does evaluate the LLM's code, lives outside core/lib. Checked on the
    # syntax tree: no call of these methods, and no symbol naming one (which
    # could reach it through Kernel#method), except the names
    # Rax::Analysis matches in the LLM's source, which it never calls. The
    # one call of eval is Guest's call into the restricted box (rax-next 4):
    # Ruby::Box#eval on the box, which evaluates there and never in the host,
    # with code the host built (the driver's source, a frame as a dumped
    # string literal).
    BOX_CALL = ["guest.rb", "box", :eval].freeze
    FORBIDDEN = %i[eval instance_eval class_eval module_eval instance_exec class_exec send __send__ public_send
                   define_method const_get binding].freeze
    NAME_LISTS = { "analysis.rb" => "DEFINING_CALLS" }.freeze

    def test_the_core_has_no_eval_or_reflective_dispatch
      offenders = core_files.flat_map do |file|
        tree = Ruby::Prism.parse_file(file).value
        exempt = NAME_LISTS[File.basename(file)]
        found = []
        walk = lambda do |node, in_list|
          case node
          when Ruby::Prism::CallNode
            box_call = [File.basename(file), node.receiver.is_a?(Ruby::Prism::LocalVariableReadNode) && node.receiver.name.to_s,
                        node.name] == BOX_CALL
            found << "#{File.basename(file)}:#{node.location.start_line}: call of #{node.name}" if FORBIDDEN.include?(node.name) && !box_call
          when Ruby::Prism::SymbolNode
            if FORBIDDEN.include?(node.unescaped.to_sym) && !in_list
              found << "#{File.basename(file)}:#{node.location.start_line}: symbol :#{node.unescaped}"
            end
          end
          in_list ||= node.is_a?(Ruby::Prism::ConstantWriteNode) && node.name.to_s == exempt
          node.compact_child_nodes.each { walk.call(_1, in_list) }
        end
        walk.call(tree, false)
        found
      end
      assert_empty offenders
    end

    # D-0030: RAX runs on ruby master with the box patches; the default gem and the parser the core relies on are
    # those of the master it is built on. A change here is a deliberate re-pin.
    STDLIB_VERSIONS = { "json" => "3.3.2", "Ruby::Prism" => "2.3.0" }.freeze

    def test_default_gem_versions_match_the_pin
      script = "require 'json'; puts JSON::VERSION, Ruby::Prism::VERSION"
      out, err, status = Open3.capture3(RbConfig.ruby, "--disable-gems", "-e", script)
      assert status.success?, err
      assert_equal STDLIB_VERSIONS.values, out.lines.map(&:chomp)
    end
  end
end
