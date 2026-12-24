# frozen_string_literal: true

require "test_helper"
require "open3"
require "json"
require "support/guest_helper"
require "support/fake_http_server"

module RWS
  module Agent
    # Real Codex, fake model (D-0026). A scripted Responses API server stands in for the model: its first reply asks
    # Codex's shell tool to run `rws ruby`, and the test reads what Codex sent back. It checks the path a real model
    # takes, not what a real model would choose: `rws setup codex`'s rule lets `rws ruby` out of Codex's sandbox, the
    # host keeps the session between calls, and the box still holds. Codex must be on PATH (CI installs it).
    class CodexShellTest < Minitest::Test
      include GuestHelper

      BIN = File.expand_path("../../bin", __dir__)

      def setup
        skip "codex is not on PATH" unless system("codex", "--version", out: File::NULL, err: File::NULL)
        make_dirs
        @home = File.join(@root, "home")
        @codex_home = File.join(@root, "codex-home")
        Dir.mkdir(@codex_home)
        system("git", "init", "-q", @project, exception: true)
        system({ "CODEX_HOME" => @codex_home }, File.join(BIN, "rws"), "setup", "codex", out: File::NULL, exception: true)
      end

      def teardown
        @server&.close
        remove_dirs
      end

      def sse(*items)
        events = [{ "type" => "response.created", "response" => { "id" => "resp" } }]
        items.each_with_index { |item, i| events << { "type" => "response.output_item.done", "output_index" => i, "item" => item } }
        events << { "type" => "response.completed",
                    "response" => { "id" => "resp", "usage" => { "input_tokens" => 1, "output_tokens" => 1, "total_tokens" => 2 } } }
        { status: 200, headers: { "content-type" => "text/event-stream" },
          body: events.map { "event: #{_1['type']}\ndata: #{JSON.generate(_1)}\n\n" }.join }
      end

      def shell(cmd, id) = { "type" => "function_call", "id" => "fc_#{id}", "call_id" => "call_#{id}", "name" => "exec_command",
                             "arguments" => JSON.generate("cmd" => cmd) }

      def final_text(text) = { "type" => "message", "role" => "assistant", "id" => "msg", "status" => "completed",
                            "content" => [{ "type" => "output_text", "text" => text, "annotations" => [] }] }

      # Runs one `codex exec` turn whose model makes the given shell calls, one per reply, and returns what Codex
      # sent back for each call.
      def codex_runs(*cmds)
        @server = FakeHTTPServer.new([*cmds.each_with_index.map { |c, i| sse(shell(c, i)) }, sse(final_text("done"))])
        File.write(File.join(@codex_home, "config.toml"), <<~TOML, mode: "a")
          model = "fake-model"
          model_provider = "fake"
          [model_providers.fake]
          name = "fake"
          base_url = #{@server.url('/v1').dump}
          wire_api = "responses"
        TOML
        env = { "CODEX_HOME" => @codex_home, "RWS_HOME" => @home, "RWS_RUBY" => RbConfig.ruby,
                "PATH" => "#{BIN}#{File::PATH_SEPARATOR}#{ENV['PATH']}" }
        out, err, status = Open3.capture3(env, "codex", "exec", "--json", "--ephemeral", "--sandbox", "workspace-write",
                                          "do the task", stdin_data: "", chdir: @project)
        assert status.success?, "codex failed: #{err[-2000, 2000]}\n#{out[-2000, 2000]}"
        @server.requests.drop(1).map do |request|
          JSON.parse(request.body)["input"].select { _1["type"] == "function_call_output" }.last.fetch("output").to_s
        end
      end

      def test_codex_runs_rws_ruby_outside_its_sandbox_and_keeps_the_session
        first, second = codex_runs("rws ruby -e 'x = 6 * 7'", "rws ruby -e 'x + 1'")
        assert_match(/turn 1 ok in [\d.]+ ms/, first)
        assert_match(/=> 43 \(Integer\)/, second)
        journal = Dir.glob(File.join(@home, "projects", "*", "journal.jsonl")).first
        assert journal, "the host wrote no journal outside the project: the rule did not take rws ruby out of the sandbox"
      end

      def codex_sandbox_works?
        system({ "CODEX_HOME" => @codex_home }, "codex", "sandbox", "-P", ":workspace", "-C", @project, "--", "true",
               out: File::NULL, err: File::NULL)
      end

      def test_without_the_rule_rws_ruby_says_what_to_do
        skip "Codex's own sandbox cannot start here (bwrap needs user namespaces)" unless codex_sandbox_works?
        File.delete(File.join(@codex_home, "rules", "rws.rules"))
        out, = codex_runs("rws ruby -e 1")
        assert_match(/rws: (cannot reach|cannot start|the project's host did not start).*rws setup codex/, out)
        refute_match(/from .*client\.rb/, out)
      end

      def test_the_box_holds_under_codex
        out, = codex_runs("rws ruby -e 'File.read(#{@secret.dump})'")
        assert_match(/Errno::/, out)
        refute_match(/rws-test-secret/, out)
      end

      def test_an_edit_through_codex_is_journaled_and_undone
        wrote, undone = codex_runs("rws ruby -e 'File.write(\"b.txt\", \"new\")'", "rws undo")
        assert_match(/files written: b\.txt/, wrote)
        assert_match(/undone: b\.txt/, undone)
        refute File.exist?(File.join(@project, "b.txt"))
      end
    end
  end
end
