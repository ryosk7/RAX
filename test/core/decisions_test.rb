# frozen_string_literal: true

require "test_helper"
require "open3"
require "prism"
require "tmpdir"
require "fileutils"

# The person's decisions are kept as Ruby in .rax/decisions.rb, which every session of this project loads. This checks
# what the file states: ids in order with no gap, known statuses, earlier decisions in `replaces`, and that every
# decision the repository names exists.
class DecisionsTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)

  def setup
    load File.join(ROOT, ".rax", "decisions.rb") unless defined?(::Decisions)
  end

  def test_ids_run_in_order_with_no_gap
    ids = Decisions.all.map(&:id)
    assert_equal (1..ids.size).map { format("D-%04d", _1) }, ids
  end

  def test_each_decision_is_complete
    Decisions.all.each do |d|
      assert_match(/\A2026-\d\d-\d\d\z/, d.date, d.id)
      refute_empty d.headline, d.id
      assert d.text.end_with?("\n"), d.id
      d.replaces.each_key { |earlier| assert_operator earlier, :<, d.id, "#{d.id} replaces a later #{earlier}" }
    end
    assert_includes Decisions["D-0026"].replaced_by.keys, "D-0027"
    assert_equal "superseded", Decisions["D-0014"].status
  end

  def test_every_decision_the_repository_names_exists
    names, = Open3.capture2("git", "-C", ROOT, "ls-files", "-z")
    known = Decisions.all.map(&:id)
    missing = names.split("\0").flat_map do |name|
      path = File.join(ROOT, name)
      next [] unless File.file?(path)

      text = File.binread(path).force_encoding(Encoding::UTF_8).scrub
      text.scan(/\bD-\d{4}\b/).uniq.reject { known.include?(_1) }.map { "#{name}: #{_1}" }
    end
    assert_empty missing
  end

  def test_the_rules_find_no_violation_in_the_repository
    assert_output(/over \d+ files: no violations\n\z/) { Decisions.check(ROOT) }
  end

  def test_the_rules_find_an_mcp_server_and_a_jit_flag
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "core/lib/rax"))
      File.write(File.join(root, "core/lib/rax/mcp.rb"), "module Rax\n  module MCP\n    X = { \"jsonrpc\" => 1 }\n  end\nend\n")
      File.write(File.join(root, "core/lib/rax/client.rb"), "spawn(\"ruby\", \"--yjit\", \"cli.rb\")\n")
      out, = capture_io { Decisions.check(root) }
      assert_match(/over 2 files: 4 violations/, out)
      assert_includes out, "D-0015: core/lib/rax/client.rb:1 names \"--yjit\""
      assert_includes out, "D-0027: core/lib/rax/mcp.rb exists (a plugin or the MCP server)"
      assert_includes out, "D-0027: core/lib/rax/mcp.rb:3 names \"jsonrpc\""
    end
  end
end
