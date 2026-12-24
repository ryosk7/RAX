# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "fileutils"

# The design's checkable facts are kept as Ruby in .rws/design.rb (D-0034). This checks that the repository matches
# them, and that the check finds each kind of difference.
class DesignTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def setup
    load File.join(ROOT, ".rws", "design.rb") unless defined?(::Design)
  end

  def test_the_repository_matches_the_facts
    assert_output(/: no differences\n\z/) { Design.check(ROOT) }
  end

  def test_every_fact_says_what_it_is_for
    (Design::FRAMES + Design::RECORDS).each do |fact|
      refute_empty fact.about, fact.to_s
      fact.fields.each { |field, meaning| refute_empty meaning, "#{fact}: #{field}" }
    end
    (Design::COMMANDS + Design::ENV_VARS).each { refute_empty _1.about, _1.to_s }
  end

  def test_the_check_finds_each_kind_of_difference
    Dir.mktmpdir do |root|
      write(root, "core/guest/driver.rb", <<~RUBY)
        def boot = { "t" => "boot", "ruby" => 1, "platform" => 2, "boot_ms" => 3, "locals" => 4, "extra" => 5 }
        def odd = { "t" => "odd" }
      RUBY
      write(root, "core/lib/rws/session.rb", <<~RUBY)
        def x
          record = { "turn" => 1, "dir" => 2, "from" => 3 }
          journal(:turn_edits, **record.transform_keys(&:to_sym))
          journal(:new_kind, a: 1)
        end
        # design 99.1
      RUBY
      write(root, "core/lib/rws/cli.rb", %(COMMANDS = %w[ruby undo reset stop doctor host version --version extra].freeze\n))
      write(root, "agents/lib/rws/agent/commands.rb", %(CLI.add_command("setup", "") {}\nENV["RWS_NEW"]\n))
      write(root, "README.md", "See core/lib/rws/gone.rb and core/lib/rws/mcp.rb.\n")
      write(root, "core/lib/rws/mcp.rb", "")
      write(root, "docs/design/rws-design.md", "## 1. Scope\n")

      out, = capture_io { Design.check(root) }
      [
        "frames: boot: field extra is not in the facts",
        "frames: odd: a frame in the code, not in the facts",
        "frames: run: no such frame in the code",
        "records: turn_edits: field to is not in the code",
        "records: new_kind: a record in the code, not in the facts",
        "commands: extra: a command in the code, not in the facts",
        "commands: hook: no such command in the code",
        "env: RWS_NEW: read by the code, not in the facts",
        "env: RWS_HOME: in the facts, not in the code",
        "paths: README.md:1 names core/lib/rws/gone.rb, which does not exist",
        "paths: README.md:1 names core/lib/rws/mcp.rb as removed, and it exists",
        "sections: core/lib/rws/session.rb:6 cites design 99.1, which is no section",
      ].each { assert_includes out, _1 }
    end
  end

  private

  def write(root, rel, text)
    path = File.join(root, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end
end
