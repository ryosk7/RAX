# frozen_string_literal: true

require "test_helper"
require "json"

module Rax
  # The Codex plugin (rax-next 2) carries the skills; .agents/plugins/marketplace.json lists the repository as a local
  # marketplace. Codex 0.174 starts a plugin's stdio server in the session's directory, resolves `./` there, passes no
  # plugin root and declares no MCP roots, and it no longer runs plugin hooks; so the server is added with
  # `codex mcp add` and the hook in hooks.json, as README says.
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

    def test_readme_says_how_to_add_the_server_and_the_hook_to_codex
      readme = File.read(File.join(ROOT, "README.md"))
      assert_includes readme, "codex mcp add rax -- /path/to/RAX/bin/rax mcp"
      assert_includes readme, "/path/to/RAX/bin/rax hook session-start"
    end

    # Codex shows the server's instructions on their own; the first 512 characters must stand alone (rax-next 2).
    def test_the_instructions_fit_codex
      require "rax/mcp"
      assert_operator MCP::INSTRUCTIONS.size, :<=, 512
    end
  end
end
