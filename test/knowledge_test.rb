# frozen_string_literal: true

require "test_helper"
require "open3"
require "tmpdir"
require "fileutils"

# What was measured (.rws/evidence.rb) and what was tried and stopped (.rws/history.rb), D-0034 and D-0035. The
# records they rest on are in git history only; this checks that each one stands there, at the commit, path, line or
# heading named, and that each check finds what it is for.
class KnowledgeTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  SOURCE = /\A(\h{12}):([\w.\/-]+)(?::(\d+))?\z/

  def setup
    %w[decisions design evidence history].each do |name|
      load File.join(ROOT, ".rws", "#{name}.rb") unless Object.const_defined?(name.capitalize)
    end
  end

  def test_the_evidence_and_the_history_have_no_problems
    assert_output(/: no problems\n\z/) { Evidence.check(ROOT) }
    assert_output(/: no problems\n\z/) { History.check(ROOT) }
  end

  def test_every_item_says_what_came_out_and_where_its_record_is
    History::ATTEMPTS.each { |a| [a.idea, a.result, a.lesson].each { refute_empty _1, a.id } }
    Evidence::RUNS.each { |r| [r.question, r.answer].each { refute_empty _1, r.id } }
    (Evidence.all + History::ATTEMPTS).each { assert_match SOURCE, _1.source, _1.id }
  end

  def test_every_record_stands_in_git_where_its_item_says
    texts = Hash.new do |h, key|
      out, status = Open3.capture2("git", "-C", ROOT, "show", key)
      h[key] = status.success? ? out : flunk("git show #{key} failed: the record is not in this clone's history")
    end
    (Evidence.all + History::ATTEMPTS).each do |item|
      commit, path, line = item.source.match(SOURCE).captures
      text = texts["#{commit}:#{path}"]
      case item
      when Evidence::Entry then assert_match(/\A## #{item.id}\. /, text.lines[line.to_i - 1], item.id)
      when Evidence::Probe then assert_match(/\A\| #{item.id} \|/, text.lines[line.to_i - 1], item.id)
      when History::Attempt then assert(text.each_line.any? { _1.chomp == item.at }, "#{item.id}: no heading #{item.at}")
      end
    end
  end

  def test_the_items_the_docs_cite_are_there
    assert_equal "E27", Evidence["E27"].id
    assert_match(/Prism/, Evidence["E27"].title)
    refute_empty Evidence["E27"].result
    assert Evidence["E1"].old
    refute Evidence["E27"].old
    assert_match(/observing a turn/, Evidence["X7"].what)
    assert_match(/12\.0%/, Evidence["G5'"].answer)
  end

  def test_the_checks_find_a_missing_citation_run_and_decision
    Dir.mktmpdir do |root|
      path = File.join(root, "docs/design/rws-design.md")
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "a [measured: E99] b\n")
      out, = capture_io { Evidence.check(root) }
      assert_includes out, "docs/design/rws-design.md:1 cites E99, which is no evidence"
    end
    none = "D-#{9 * 1111}" # a decision that does not exist, not written as one
    bad = History::ATTEMPTS.first.with(evidence: ["no-run"], decisions: [none])
    assert_equal ["subset-interpreter: no Evidence run no-run", "subset-interpreter: no decision #{none}"],
                 History.send(:problems_of, bad, ROOT)
  end
end
