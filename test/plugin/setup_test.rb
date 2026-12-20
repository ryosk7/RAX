# frozen_string_literal: true

require "test_helper"
require "json"
require "open3"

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
        assert_equal ["Read", "Bash(rax ruby *)", "Bash(rax undo *)", "Bash(rax work *)"], settings.dig("permissions", "allow")
        assert_equal ["rax ruby *", "rax undo *", "rax work *"], settings.dig("sandbox", "excludedCommands")
        assert_equal HOOK, settings.dig("hooks", "SessionStart")
        Setup::WORK_HOOKS.each do |event, command|
          assert_equal [{ "hooks" => [{ "type" => "command", "command" => command, "timeout" => 10 }] }],
                       settings.dig("hooks", event), event
        end
        assert_nil settings["autoCompactWindow"]
        assert_equal 1, File.read(File.join(home, "CLAUDE.md")).scan(Setup::BEGIN_MARK).size
      end
    end

    def test_setup_for_one_project_keeps_the_entries_out_of_git
      require "rax/setup"
      require "tmpdir"
      require "stringio"
      Dir.mktmpdir do |dir|
        project = File.realpath(dir)
        system("git", "init", "-q", project, exception: true)
        File.write(File.join(project, "CLAUDE.md"), "# project\n")
        2.times { assert_equal 0, Setup.claude_project(project, out: StringIO.new) }
        settings = JSON.parse(File.read(File.join(project, ".claude", "settings.local.json")))
        assert_equal ["Bash(rax ruby *)", "Bash(rax undo *)", "Bash(rax work *)"], settings.dig("permissions", "allow")
        assert_equal HOOK, settings.dig("hooks", "SessionStart")
        guide = File.read(File.join(project, "CLAUDE.md"))
        assert guide.start_with?("# project\n\n")
        assert_equal 1, guide.scan(Setup::BEGIN_MARK).size
        exclude = File.readlines(File.join(project, ".git", "info", "exclude"), chomp: true)
        assert_equal 1, exclude.count(".claude/settings.local.json")
        status, = Open3.capture2("git", "-C", project, "status", "--porcelain")
        assert_equal ["?? CLAUDE.md"], status.lines.map(&:chomp)
      end
    end

    # The auto-compaction window is the person's setting: proposed, and written only with --window.
    def test_the_window_is_written_only_when_asked
      require "rax/setup"
      require "tmpdir"
      require "stringio"
      Dir.mktmpdir do |home|
        out = StringIO.new
        Setup.claude(home: home, out: out)
        assert_match(/--window 100000/, out.string)
        assert_nil JSON.parse(File.read(File.join(home, "settings.json")))["autoCompactWindow"]
        Setup.claude(home: home, out: StringIO.new, window: 100_000)
        assert_equal 100_000, JSON.parse(File.read(File.join(home, "settings.json")))["autoCompactWindow"]
        require "rax/cli"
        capture_io { assert_equal 2, CLI.main(["setup", "claude", "--window", "5000"]) }
      end
    end

    # The command on PATH is usually a link to bin/rax; it must still find its checkout.
    def test_a_link_to_bin_rax_finds_its_checkout
      require "tmpdir"
      Dir.mktmpdir do |dir|
        link = File.join(dir, "rax")
        File.symlink(File.join(ROOT, "bin", "rax"), link)
        out, err, status = Open3.capture3({ "RAX_RUBY" => RbConfig.ruby }, link, "version")
        assert status.success?, err
        assert_match(/\Arax \d/, out)
      end
    end
  end
end
