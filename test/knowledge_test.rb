# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "fileutils"

# The index of what was measured (.rws/evidence.rb) and of what was tried and stopped (.rws/history.rb), D-0034. This
# checks that both match the records they rest on, and that each check finds what it is for.
class KnowledgeTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def setup
    %w[decisions design evidence history].each do |name|
      load File.join(ROOT, ".rws", "#{name}.rb") unless Object.const_defined?(name.capitalize)
    end
  end

  def test_the_evidence_matches_its_records
    assert_output(/: no problems\n\z/) { Evidence.check(ROOT) }
  end

  def test_the_history_matches_its_records
    assert_output(/: no problems\n\z/) { History.check(ROOT) }
  end

  def test_the_evidence_reads_the_entries_and_probes_from_their_files
    Dir.chdir(ROOT) do
      assert_equal "E27", Evidence["E27"].id
      assert_match(/Prism/, Evidence["E27"].title)
      refute_empty Evidence["E27"].result
      assert Evidence["E1"].old
      refute Evidence["E27"].old
      assert_match(/observing a turn/, Evidence["X7"].what)
      assert_match(/12\.0%/, Evidence["G5'"].answer)
    end
  end

  def test_every_attempt_and_run_says_what_came_out
    History::ATTEMPTS.each { |a| [a.idea, a.result, a.lesson].each { refute_empty _1, a.id } }
    Evidence::RUNS.each { |r| [r.question, r.answer].each { refute_empty _1, r.id } }
  end

  def test_the_checks_find_a_missing_citation_a_number_and_a_heading
    Dir.mktmpdir do |root|
      write(root, "docs/design/rws-design.md", "a [measured: E99] b\n")
      write(root, "experiments/g5p/results.md", "nothing here\n")
      out, = capture_io { Evidence.check(root) }
      assert_includes out, "docs/design/rws-design.md:1 cites E99, which is no evidence"
      assert_includes out, "G5': -12.0% does not stand in experiments/g5p/results.md"
      assert_includes out, "experiments/c8/results.md: no such file"

      write(root, "docs/design/ruby-behind.md", "## 6. Something else\n")
      out, = capture_io { History.check(root) }
      assert_includes out, "session-map: no heading \"## 6. Less reading and searching: the map at session start\""
      assert_includes out, "session-map: \"median ratio P/A of 1.07\" does not stand in docs/design/ruby-behind.md"
      assert_includes out, "own-agent-loop: experiments/c10/results.md does not exist"
    end
  end

  private

  def write(root, rel, text)
    path = File.join(root, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end
end
