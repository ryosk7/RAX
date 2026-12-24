# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "fileutils"
require "rws/agent/knowledge"

module RWS
  module Agent
    # What the model is told about .rws before it starts (D-0021).
    class KnowledgeTest < Minitest::Test
      def setup
        @project = File.realpath(Dir.mktmpdir("rws-knowledge-"))
      end

      def teardown = FileUtils.rm_rf(@project)

      def test_no_rws_is_no_note
        assert_nil Knowledge.note(@project)
      end

      def test_each_file_is_named_with_its_first_comment
        dir = File.join(@project, ".rws")
        Dir.mkdir(dir)
        File.write(File.join(dir, "sales.rb"), "# frozen_string_literal: true\n\n# Monthly sales totals. Usage: Sales.by_item(path)\nmodule Sales; end\n")
        File.write(File.join(dir, "bare.rb"), "X = 1\n")
        File.write(File.join(dir, "evil.rb"), "# \e[31mred\e[0m title\n")
        File.write(File.join(dir, "notes.md"), "# not Ruby\n")
        File.symlink(File.join(dir, "bare.rb"), File.join(dir, "link.rb"))
        note = Knowledge.note(@project)
        assert_equal "This project's .rws already holds Ruby knowledge, loaded into the session `rws ruby` reaches:\n" \
                     "- .rws/bare.rb\n- .rws/evil.rb: \\e[31mred\\e[0m title\n" \
                     "- .rws/sales.rb: Monthly sales totals. Usage: Sales.by_item(path)\n" \
                     "Use it where it fits instead of redoing the work.", note
        refute_includes note, "\e"
      end
    end
  end
end
