# frozen_string_literal: true

require "test_helper"
require "json"
require "open3"

module RWS
  module Agent
    # `rws setup codex|claude` (D-0026, D-0027): the only way rws is installed. It writes what lets `rws ruby` run
    # outside the agent's sandbox without a prompt, the SessionStart hook and a short guide, and keeps the rest.
    class SetupTest < Minitest::Test
      ROOT = File.expand_path("../..", __dir__)
      HOOK = [{ "hooks" => [{ "type" => "command", "command" => "#{File.join(ROOT, 'bin', 'rws')} hook session-start",
                              "timeout" => 10 }] }].freeze

      def test_there_is_no_mcp_server_or_plugin
        %w[core/lib/rws/mcp.rb .claude-plugin .codex-plugin .agents skills hooks].each do |path|
          refute File.exist?(File.join(ROOT, path)), path
        end
      end

      def test_readme_says_how_to_set_up_each_agent
        readme = File.read(File.join(ROOT, "README.md"))
        assert_includes readme, "rws setup codex"
        assert_includes readme, "rws setup claude"
      end

      def test_setup_writes_the_rule_and_one_guide_section
        require "rws/agent/setup"
        require "tmpdir"
        require "stringio"
        Dir.mktmpdir do |home|
          File.write(File.join(home, "AGENTS.md"), "# mine\n")
          File.write(File.join(home, "hooks.json"), JSON.generate("hooks" => { "Stop" => [] }))
          2.times { assert_equal 0, Setup.codex(home: home, out: StringIO.new) }
          rule = File.read(File.join(home, "rules", "rws.rules"))
          assert_includes rule, %(prefix_rule(pattern = [["rws", #{Setup::BIN.dump}], ["ruby", "undo"]], decision = "allow"))
          agents = File.read(File.join(home, "AGENTS.md"))
          assert agents.start_with?("# mine\n\n")
          assert_equal 1, agents.scan(Setup::BEGIN_MARK).size
          assert_includes agents, "rws ruby -e"
          hooks = JSON.parse(File.read(File.join(home, "hooks.json")))
          assert_equal({ "Stop" => [], "SessionStart" => HOOK }, hooks["hooks"])
        end
      end

      def test_setup_for_claude_code_keeps_the_persons_settings
        require "rws/agent/setup"
        require "tmpdir"
        require "stringio"
        Dir.mktmpdir do |home|
          File.write(File.join(home, "settings.json"), JSON.generate("model" => "x", "permissions" => { "allow" => ["Read"] }))
          2.times { assert_equal 0, Setup.claude(home: home, out: StringIO.new) }
          settings = JSON.parse(File.read(File.join(home, "settings.json")))
          assert_equal "x", settings["model"]
          assert_equal ["Read", "Bash(rws ruby *)", "Bash(rws undo *)"], settings.dig("permissions", "allow")
          assert_equal ["rws ruby *", "rws undo *"], settings.dig("sandbox", "excludedCommands")
          assert_equal HOOK, settings.dig("hooks", "SessionStart")
          assert_equal 1, File.read(File.join(home, "CLAUDE.md")).scan(Setup::BEGIN_MARK).size
        end
      end

      def test_setup_rewrites_a_hook_of_a_moved_checkout
        require "rws/agent/setup"
        old = { "hooks" => { "SessionStart" => [{ "hooks" => [{ "type" => "command",
                                                                 "command" => "/old/place/bin/rws hook session-start" }] }],
                             "UserPromptSubmit" => [{ "hooks" => [{ "type" => "command",
                                                                     "command" => "/old/place/bin/rws hook user-prompt-submit" }] }] } }
        Setup.add_handoff!(Setup.claude_settings!(old))
        assert_equal HOOK, old.dig("hooks", "SessionStart")
        assert_equal [{ "hooks" => [Setup::HANDOFF] }], old.dig("hooks", "UserPromptSubmit")
      end

      def test_the_handoff_hook_only_when_asked
        require "rws/agent/setup"
        require "tmpdir"
        require "stringio"
        hook = [{ "hooks" => [{ "type" => "command", "command" => "#{File.join(ROOT, 'bin', 'rws')} hook user-prompt-submit",
                                "timeout" => 10 }] }]
        Dir.mktmpdir do |home|
          Setup.claude(home: home, out: StringIO.new)
          assert_nil JSON.parse(File.read(File.join(home, "settings.json"))).dig("hooks", "UserPromptSubmit")
          2.times { assert_equal 0, Setup.claude(home: home, out: StringIO.new, handoff: true) }
          settings = JSON.parse(File.read(File.join(home, "settings.json")))
          assert_equal hook, settings.dig("hooks", "UserPromptSubmit")
          assert_equal HOOK, settings.dig("hooks", "SessionStart")
        end
        Dir.mktmpdir do |dir|
          project = File.realpath(dir)
          system("git", "init", "-q", project, exception: true)
          Setup.claude_project(project, out: StringIO.new, handoff: true)
          assert_equal hook, JSON.parse(File.read(File.join(project, ".claude", "settings.local.json"))).dig("hooks", "UserPromptSubmit")
        end
      end

      def test_setup_for_one_project_keeps_the_entries_out_of_git
        require "rws/agent/setup"
        require "tmpdir"
        require "stringio"
        Dir.mktmpdir do |dir|
          project = File.realpath(dir)
          system("git", "init", "-q", project, exception: true)
          File.write(File.join(project, "CLAUDE.md"), "# project\n")
          2.times { assert_equal 0, Setup.claude_project(project, out: StringIO.new) }
          settings = JSON.parse(File.read(File.join(project, ".claude", "settings.local.json")))
          assert_equal ["Bash(rws ruby *)", "Bash(rws undo *)"], settings.dig("permissions", "allow")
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

      # The command on PATH is usually a link to bin/rws; it must still find its checkout.
      def test_a_link_to_bin_rws_finds_its_checkout
        require "tmpdir"
        Dir.mktmpdir do |dir|
          link = File.join(dir, "rws")
          File.symlink(File.join(ROOT, "bin", "rws"), link)
          out, err, status = Open3.capture3({ "RWS_RUBY" => RbConfig.ruby }, link, "version")
          assert status.success?, err
          assert_match(/\Arws \d/, out)
        end
      end
    end
  end
end
