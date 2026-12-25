# frozen_string_literal: true

require "test_helper"
require "json"
require "stringio"
require "support/guest_helper"
require "rws/agent/hook"
require "rws/agent/definitions"

module RWS
  module Agent
    # The hook after a search: the definitions of the names searched for that nothing has shown yet.
    class DefinitionsTest < Minitest::Test
      include GuestHelper

      def setup
        make_dirs
        @home = File.join(@root, "home")
        system("git", "init", "-q", @project, exception: true)
      end

      def teardown = remove_dirs

      def file(path, text)
        path = File.join(@project, path)
        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, text)
      end

      def after(command, output = "", **input)
        out = StringIO.new
        input = { "cwd" => @project, "hook_event_name" => "PostToolUse", "tool_name" => "Bash", "tool_input" => { "command" => command },
                  "tool_response" => { "stdout" => output } }.merge(input.transform_keys(&:to_s))
        assert_equal 0, Hook.after_search(stdin: StringIO.new(JSON.generate(input)), stdout: out, env: { "RWS_HOME" => @home })
        refute_path_exists File.join(@home, "hook.log")
        return nil if out.string.empty?

        said = JSON.parse(out.string)["hookSpecificOutput"]
        assert_equal input["hook_event_name"], said["hookEventName"]
        said["additionalContext"].delete_prefix("Defined in this project (added by rws):\n")
      end

      # In each language: the whole definition and no more, with its owner.
      SOURCES = {
        "a.rb" => ["class Box\n  # Opens.\n  def open(a,\n           b)\n    a if b\n  end\n\n  def shut = 1\nend\n", "a.rb:3-6 in class Box\n  def open(a,\n           b)\n    a if b\n  end\n"],
        "a.py" => ["class Box:\n    def open(self, a):\n        if a:\n\n            return a\n\n    def shut(self):\n        pass\n", "a.py:2-5 in class Box\n    def open(self, a):\n        if a:\n\n            return a\n"],
        "a.php" => ["<?php\nclass Box\n{\n    final public function shut() { return; }\n    public static function open(\n        int $a\n    ): int {\n        return $a;\n    }\n}\n",
                    "a.php:5-9 in class Box\n    public static function open(\n        int $a\n    ): int {\n        return $a;\n    }\n"],
        "a.rs" => ["impl Box {\n    pub(crate) async fn open<T>(&self, a: T) -> T\n    where\n        T: Copy,\n    {\n        a\n    }\n    fn shut() {}\n}\n",
                   "a.rs:2-7 in impl Box\n    pub(crate) async fn open<T>(&self, a: T) -> T\n    where\n        T: Copy,\n    {\n        a\n    }\n"],
        "a.go" => ["package a\n\nfunc (b *Box) open(a int) int {\n\treturn a\n}\n\nfunc shut() {}\n", "a.go:3-5\nfunc (b *Box) open(a int) int {\n\treturn a\n}\n"],
        "a.c" => ["int shut(void);\n\nstatic int\nopen(int a,\n     int b)\n{\n#ifdef X\n  goto out;\n#endif\nout:\n  return a;\n}\n\nint shut(void) { return 1; }\n",
                  "a.c:3-12\nstatic int\nopen(int a,\n     int b)\n{\n#ifdef X\n  goto out;\n#endif\nout:\n  return a;\n}\n"],
        "a.ts" => ["export class Box {\n  private async open(a: number): Promise<number> {\n    if (a) {\n      return a;\n    }\n  }\n  shut() {}\n}\n",
                   "a.ts:2-6 in class Box\n  private async open(a: number): Promise<number> {\n    if (a) {\n      return a;\n    }\n  }\n"],
        "a.java" => ["public class Box {\n    @Override\n    public int open(int a) {\n        return a;\n    }\n    int shut() { return 1; }\n}\n",
                     "a.java:3-5 in class Box\n    public int open(int a) {\n        return a;\n    }\n"],
      }.freeze

      SOURCES.each do |path, (text, open)|
        define_method("test_a_definition_in_#{path.delete('.')}") do
          file(path, text)
          assert_equal open, after("grep -rn 'open' .")
          assert_match(/^#{Regexp.escape(path)}:\d+(?:-\d+)?(?: in \w+ Box)?\n.*shut/, after("grep -rn 'shut' ."))
        end
      end

      def test_only_what_was_not_shown_is_added
        file("a.rb", "def alpha_one\n  \"say \#{1}\"\n  two\nend\n")
        file("lib/b.rb", "class B\n  def alpha_one = 2\nend\n")
        command = "cd . && grep -rn \"def alpha_one\\|nothing_here\" -A3 --include=*.rb a.rb | head -5"
        both = "a.rb:1-4\ndef alpha_one\n  \"say \#{1}\"\n  two\nend\nlib/b.rb:2 in class B\n  def alpha_one = 2\n"
        assert_equal both, after(command)
        assert_equal both, after(command, "1:def alpha_one\n"), "a head alone is not the code"
        assert_equal both[/^lib.*/m], after(command, "1:def alpha_one\n2-  \"say \#{1}\"\n3-  two\n4-end\n")
        # What an earlier call showed, this hook's own text included, is in the conversation's transcript.
        transcript = File.join(@root, "t.jsonl")
        File.write(transcript, JSON.generate("content" => both) + "\n")
        assert_nil after(command, transcript_path: transcript)
        assert_equal both, after(command, transcript_path: "/nowhere")
      end

      def test_which_commands_count_as_a_search
        file("a.rb", "def alpha_one = 1\n")
        file("b.rb", "def function = 1\n")
        said = "a.rb:1\ndef alpha_one = 1\n"
        ["grep alpha_one a.rb", "rg -n alpha_one", "git grep -n 'alpha_one('", "ls; grep -rnE -A 3 \"x|\\balpha_one\\b\" src", "find . | xargs grep -l alpha_one"].each { assert_equal said, after(_1), _1 }
        ["ls alpha_one", "cat a.rb | grep -v alpha_one", "grep -f alpha_one a.rb", "echo grepalpha_one", "grep one a.rb", "grep -rn return .", "grep -rn 'public function' .",
         "rws <<'EOF'\nx = %w[grep alpha_one]\nsystem 'grep alpha_one'\nEOF"].each { assert_nil after(_1), _1 }
        assert_equal said, after(nil, tool_name: "Grep", tool_input: { "pattern" => "it's alpha_one" })
        assert_nil after(nil, tool_name: "Grep", tool_input: {})
        # A command that failed, such as `grep ...; ls missing`, says what it printed as its error.
        assert_equal said, after("grep alpha_one; ls none", tool_response: nil, error: "Exit code 2", hook_event_name: "PostToolUseFailure")
      end

      def test_names_that_many_share_tests_and_ignored_files_are_left_out
        4.times { |i| file("m#{i}.rb", "def shared_name = #{i}\n") }
        file("test/a_test.rb", "def only_tested = 1\n")
        file(".gitignore", "made.rb\n")
        file("made.rb", "def generated_one = 1\n")
        file("use.rb", "shared_name; only_tested; generated_one\n")
        %w[shared_name only_tested generated_one].each { assert_nil after("grep -rn #{_1} ."), _1 }
      end

      def test_a_function_with_a_parameter_of_its_name
        file("a.php", "<?php\n// \u65E5\u672C\u8A9E\nfunction zone_of($zone_of) {\n    return $zone_of;\n}\n")
        file("b.php", "<?php\nclass Box\n{\n    private $zone_of = 1;\n}\n")
        assert_equal "a.php:3-5\nfunction zone_of($zone_of) {\n    return $zone_of;\n}\n", after("grep -rn 'zone_of' .")
      end

      def test_a_function_without_a_body_is_left_out
        file("a.php", "<?php\ninterface Zone\n{\n    public function zone_of(int $a): int;\n}\n")
        assert_nil after("grep -rn 'zone_of' .")
        file("b.rs", "trait Zone {\n    fn zone_at(&self) -> u8;\n}\nimpl Zone for Box {\n    fn zone_at(&self) -> u8 { 1 }\n}\n")
        assert_equal "b.rs:5 in impl Box\n    fn zone_at(&self) -> u8 { 1 }\n", after("grep -rn 'zone_at' .")
      end

      def test_the_added_text_stays_short
        6.times { |i| file("f#{i}.rb", "def long_one#{i}\n#{"  step_#{i} = 'é'\n" * 300}end\n") }
        text = after("grep -n 'long_one0\\|long_one1\\|long_one2\\|long_one3\\|long_one4\\|long_one5' *.rb")
        assert_operator text.size, :<=, Definitions::CHARS + 50
        assert_includes text, "... to line 302\n"
      end

      def test_odd_files_do_no_harm
        file("bad.rb", "def alpha_one = '\xFF\e[2J'\n".b)
        File.symlink("/etc/passwd", File.join(@project, "link.rb"))
        assert_match(/\Abad\.rb:1\n/, after("grep alpha_one bad.rb"))
        refute_includes after("grep alpha_one bad.rb"), "\e"
        FileUtils.rm_rf(File.join(@project, ".git"))
        assert_nil after("grep alpha_one bad.rb")
      end
    end
  end
end
