# frozen_string_literal: true

require "test_helper"
require "json"

module Rax
  # The Codex plugin (rax-next 2): .codex-plugin/plugin.json points at the skills, the MCP servers and the hooks that
  # the Claude Code plugin uses too, and .agents/plugins/marketplace.json lists the repository as a local marketplace.
  # Codex resolves a stdio server's command only as a bare name or a `./` path inside the plugin.
  class CodexPluginTest < Minitest::Test
    ROOT = File.expand_path("../..", __dir__)

    def json(path) = JSON.parse(File.read(File.join(ROOT, path)))

    def test_the_manifest_points_at_files_that_exist
      manifest = json(".codex-plugin/plugin.json")
      assert_equal "rax", manifest["name"]
      assert_equal json(".claude-plugin/plugin.json")["version"], manifest["version"]
      %w[skills mcpServers hooks].each do |key|
        path = manifest.fetch(key)
        assert path.start_with?("./"), key
        assert File.exist?(File.join(ROOT, path)), "#{key}: #{path}"
      end
      assert_equal [".codex-plugin/plugin.json"], Dir.children(File.join(ROOT, ".codex-plugin")).map { ".codex-plugin/#{_1}" }
    end

    def test_the_mcp_server_is_bin_rax_by_a_contained_path
      server = json(".mcp.json").dig("mcpServers", "rax")
      assert_equal({ "command" => "./bin/rax", "args" => ["mcp"] }, server)
      assert File.executable?(File.join(ROOT, "bin", "rax"))
    end

    def test_the_marketplace_lists_the_repository
      market = json(".agents/plugins/marketplace.json")
      assert_equal [{ "source" => "local", "path" => "./" }], market["plugins"].map { _1["source"] }
      assert_equal ["rax"], market["plugins"].map { _1["name"] }
    end

    # Codex shows the server's instructions on their own; the first 512 characters must stand alone (rax-next 2).
    def test_the_instructions_fit_codex
      require "rax/mcp"
      assert_operator MCP::INSTRUCTIONS.size, :<=, 512
    end
  end
end
