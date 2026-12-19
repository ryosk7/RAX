# frozen_string_literal: true

require "test_helper"
require "json"

module Rax
  # The Codex plugin (rax-next 2) carries the skills; .agents/plugins/marketplace.json lists the repository as a local
  # marketplace. Codex 0.174 starts a plugin's stdio server in the session's directory, resolves `./` there, passes no
  # plugin root and declares no MCP roots, and it no longer runs plugin hooks. Codex reaches the session through
  # `rax ruby` instead (D-0026): `rax setup codex` writes the rule and AGENTS.md lines, and the hook goes in hooks.json.
  class CodexPluginTest < Minitest::Test
    ROOT = File.expand_path("../..", __dir__)

    def json(path) = JSON.parse(File.read(File.join(ROOT, path)))

    def test_the_manifest_points_at_the_skills
      manifest = json(".codex-plugin/plugin.json")
      assert_equal "rax", manifest["name"]
      assert_equal json(".claude-plugin/plugin.json")["version"], manifest["version"]
      assert_equal "./skills/", manifest["skills"]
      assert File.exist?(File.join(ROOT, "skills", "ruby-workspace", "SKILL.md"))
      assert_nil manifest["mcpServers"]
      assert_equal ["plugin.json"], Dir.children(File.join(ROOT, ".codex-plugin"))
    end

    def test_the_marketplace_lists_the_repository
      market = json(".agents/plugins/marketplace.json")
      assert_equal [{ "source" => "local", "path" => "./" }], market["plugins"].map { _1["source"] }
      assert_equal ["rax"], market["plugins"].map { _1["name"] }
    end

    def test_readme_says_how_to_set_up_codex_and_the_hook
      readme = File.read(File.join(ROOT, "README.md"))
      assert_includes readme, "rax setup codex"
      assert_includes readme, "/path/to/RAX/bin/rax hook session-start"
    end

    def test_setup_writes_the_rule_and_one_guide_section
      require "rax/setup"
      require "tmpdir"
      require "stringio"
      Dir.mktmpdir do |home|
        File.write(File.join(home, "AGENTS.md"), "# mine\n")
        2.times { assert_equal 0, Setup.codex(home: home, out: StringIO.new) }
        rule = File.read(File.join(home, "rules", "rax.rules"))
        assert_includes rule, %(prefix_rule(pattern = [["rax", #{Setup::BIN.dump}], ["ruby", "undo"]], decision = "allow"))
        agents = File.read(File.join(home, "AGENTS.md"))
        assert agents.start_with?("# mine\n\n")
        assert_equal 1, agents.scan(Setup::BEGIN_MARK).size
        assert_includes agents, "rax ruby -e"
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
        assert_equal 1, File.read(File.join(home, "CLAUDE.md")).scan(Setup::BEGIN_MARK).size
      end
    end

    # Codex shows the server's instructions on their own; the first 512 characters must stand alone (rax-next 2).
    def test_the_instructions_fit_codex
      require "rax/mcp"
      assert_operator MCP::INSTRUCTIONS.size, :<=, 512
    end
  end
end
