# frozen_string_literal: true

require "test_helper"
require "json"

module Rax
  # `rax setup codex|claude` (D-0026, D-0027): the only way RAX is installed. It writes what lets `rax ruby` run
  # outside the agent's sandbox without a prompt, the SessionStart hook and a short guide, and keeps the rest.
  class SetupTest < Minitest::Test
    ROOT = File.expand_path("../..", __dir__)
    HOOK = [{ "hooks" => [{ "type" => "command", "command" => "#{File.join(ROOT, 'bin', 'rax')} hook session-start",
                            "timeout" => 10 }] }].freeze

    def test_there_is_no_mcp_server_or_plugin
      %w[core/lib/rax/mcp.rb .claude-plugin .codex-plugin .agents skills hooks].each do |path|
        refute File.exist?(File.join(ROOT, path)), path
      end
    end

    def test_readme_says_how_to_set_up_each_agent
      readme = File.read(File.join(ROOT, "README.md"))
      assert_includes readme, "rax setup codex"
      assert_includes readme, "rax setup claude"
    end

    def test_setup_writes_the_rule_and_one_guide_section
      require "rax/setup"
      require "tmpdir"
      require "stringio"
      Dir.mktmpdir do |home|
        File.write(File.join(home, "AGENTS.md"), "# mine\n")
        File.write(File.join(home, "hooks.json"), JSON.generate("hooks" => { "Stop" => [] }))
        2.times { assert_equal 0, Setup.codex(home: home, out: StringIO.new) }
        rule = File.read(File.join(home, "rules", "rax.rules"))
        assert_includes rule, %(prefix_rule(pattern = [["rax", #{Setup::BIN.dump}], ["ruby", "undo"]], decision = "allow"))
        agents = File.read(File.join(home, "AGENTS.md"))
        assert agents.start_with?("# mine\n\n")
        assert_equal 1, agents.scan(Setup::BEGIN_MARK).size
        assert_includes agents, "rax ruby -e"
        hooks = JSON.parse(File.read(File.join(home, "hooks.json")))
        assert_equal({ "Stop" => [], "SessionStart" => HOOK }, hooks["hooks"])
      end
    end

    def test_setup_for_claude_code_keeps_the_persons_settings
      require "rax/setup"
      require "tmpdir"
      require "stringio"
      Dir.mktmpdir do |home|
        File.write(File.join(home, "settings.json"), JSON.generate("model" => "x", "permissions" => { "allow" => ["Read"] }))
        2.times { assert_equal 0, Setup.claude(home: home, out: StringIO.new) }
        settings = JSON.parse(File.read(File.join(home, "settings.json")))
        assert_equal "x", settings["model"]
        assert_equal ["Read", "Bash(rax ruby *)", "Bash(rax undo *)"], settings.dig("permissions", "allow")
        assert_equal ["rax ruby *", "rax undo *"], settings.dig("sandbox", "excludedCommands")
        assert_equal HOOK, settings.dig("hooks", "SessionStart")
        assert_equal 1, File.read(File.join(home, "CLAUDE.md")).scan(Setup::BEGIN_MARK).size
      end
    end
  end
end
