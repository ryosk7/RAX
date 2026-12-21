# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"
require "rax/hook"
require "rax/rerun"

module Rax
  class RerunTest < Minitest::Test
    CART = <<~RUBY
      class Cart
        def initialize = @items = []
        def add(name, price) = @items << [name, price]
        def total = @items.sum { |_, p| p } * discount
        def discount = @items.size > 2 ? 0.9 : 1
        def find(name) = @items.find { _1[0] == name }[1]
      end
    RUBY
    TEST = <<~RUBY
      require "minitest/autorun"
      require "cart"
      class CartTest < Minitest::Test
        def test_total
          c = Cart.new
          c.add("a", 10)
          c.add("b", 20)
          assert_equal 27, c.total
        end

        def test_find
          c = Cart.new
          c.add("a", 10)
          assert_equal 10, c.find("z")
        end

        def test_passes = assert true
      end
    RUBY

    def setup
      @project = File.realpath(Dir.mktmpdir("rax-rerun-"))
      FileUtils.mkdir_p(File.join(@project, "lib"))
      FileUtils.mkdir_p(File.join(@project, "test"))
      File.write(File.join(@project, "lib", "cart.rb"), CART)
      File.write(File.join(@project, "test", "cart_test.rb"), TEST)
      @env = { "PATH" => File.dirname(RbConfig.ruby) }
      @command = "ruby -Ilib -Itest test/cart_test.rb"
      @output, = Open3.capture2e(@env, RbConfig.ruby, "-Ilib", "-Itest", "test/cart_test.rb", chdir: @project)
    end

    def teardown = FileUtils.rm_rf(@project)

    def input(command: @command, output: @output)
      { "tool_name" => "Bash", "cwd" => @project, "tool_input" => { "command" => command },
        "tool_response" => { "stdout" => output, "stderr" => "" } }
    end

    def test_a_failed_test_run_gets_the_trace_of_the_failing_tests
      text = Rerun.context_for(input, env: @env)
      assert_match(/^CartTest#test_total \(test\/cart_test\.rb\):$/, text)
      assert_includes text, "Cart#discount() -> 1  lib/cart.rb:5"
      assert_includes text, "Cart#total() -> 30  lib/cart.rb:4"
      assert_match(/^CartTest#test_find .*\n  raised NoMethodError: undefined method '\[\]' for nil at lib\/cart\.rb:6; locals there: name="z"/, text)
      refute_includes text, "test_passes"
    end

    # A failed run exits non-zero: Claude Code then sends PostToolUseFailure with the output in error.
    def test_a_failed_command_gets_it_too
      failed = { "hook_event_name" => "PostToolUseFailure", "tool_name" => "Bash", "cwd" => @project,
                 "tool_input" => { "command" => @command }, "error" => "Exit code 1\n#{@output}" }
      out = StringIO.new
      Hook.post_tool(stdin: StringIO.new(JSON.generate(failed)), stdout: out, env: @env.merge("RAX_HOME" => @project))
      assert_equal "PostToolUseFailure", JSON.parse(out.string).dig("hookSpecificOutput", "hookEventName")
      assert_includes JSON.parse(out.string).dig("hookSpecificOutput", "additionalContext"), "Cart#total() -> 30"
    end

    def test_nothing_is_added_unless_a_test_run_failed
      assert_nil Rerun.context_for(input(command: "ls -l"), env: @env)
      passing, = Open3.capture2e(@env, RbConfig.ruby, "-Ilib", "-Itest", "test/cart_test.rb", "-n", "test_passes", chdir: @project)
      assert_nil Rerun.context_for(input(output: passing), env: @env)
      assert_nil Rerun.context_for(input.merge("tool_name" => "Read"), env: @env)
    end

    def test_the_hook_prints_post_tool_use_context_and_never_fails
      out = StringIO.new
      assert_equal 0, Hook.post_tool(stdin: StringIO.new(JSON.generate(input)), stdout: out, env: @env.merge("RAX_HOME" => @project))
      reply = JSON.parse(out.string)
      assert_equal "PostToolUse", reply.dig("hookSpecificOutput", "hookEventName")
      assert_match(/RAX reran the failing tests/, reply.dig("hookSpecificOutput", "additionalContext"))
      assert_equal 0, Hook.post_tool(stdin: StringIO.new("not json"), stdout: StringIO.new, env: { "RAX_HOME" => @project })
      assert_match(/post-tool: JSON::ParserError/, File.read(File.join(@project, "hook.log")))
    end
  end
end
