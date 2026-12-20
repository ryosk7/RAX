# frozen_string_literal: true

require "fileutils"
require "json"
require "rax/blob_store"
require "rax/store"
require "rax/terminal"

module Rax
  # The record of the work (rax-memory.md): every prompt of the person, every tool call of the agent with its input
  # and output, and every compaction, as Claude Code's hooks report them. It lets the context be dropped without
  # losing anything: a new context gets an index computed from it (Index), and the details stay here, read with
  # `rax work` or, for steps inside the project, with `Work` in the guest.
  #
  # One JSON line per step in the project's store (work.jsonl); a text over INLINE bytes is a blob. Hooks of one
  # project may run at once, so each append holds an exclusive lock on the file. Nothing here evaluates what it
  # stores: it is data from the agent's tools (AGENTS.md).
  module Work
    FILE = "work.jsonl"
    OFF = "work.off"
    INLINE = 4096
    MAX_TEXT = 8 << 20 # a longer output is cut, and the cut is noted
    PATH_KEYS = %w[file_path notebook_path path].freeze
    # Tools whose input names the files they read or wrote; Grep and Glob default to the working directory.
    PATH_TOOLS = %w[Read Write Edit MultiEdit NotebookEdit Grep Glob LS].freeze
    WRITE_TOOLS = %w[Write Edit MultiEdit NotebookEdit].freeze

    # The work log of one project.
    class Log
      attr_reader :store

      def initialize(store)
        @store = store
        @blobs = nil
      end

      def path = @store.path(FILE)
      def off? = File.exist?(@store.path(OFF))
      def exist? = File.exist?(path)
      def blobs = @blobs ||= BlobStore.new(@store.path("blobs"))

      def off!(off)
        @store.create!
        off ? File.write(@store.path(OFF), "") : FileUtils.rm_f(@store.path(OFF))
      end

      # Appends one step and returns it with its id, which counts the steps from 1.
      def append(step)
        @store.create!
        File.open(path, File::RDWR | File::APPEND | File::CREAT | File::BINARY, 0o600) do |f|
          f.flock(File::LOCK_EX)
          step = { "id" => last_id(f) + 1, **step }
          f.write(JSON.generate(step) + "\n")
          f.fsync
          step
        end
      end

      # A text kept inline when short, as a blob when long.
      def text_fields(key, text)
        text = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub
        cut = text.bytesize > MAX_TEXT
        text = text.byteslice(0, MAX_TEXT).scrub if cut
        fields = text.bytesize > INLINE ? { "#{key}_ref" => blobs.put(text) } : { key => text }
        fields["#{key}_cut"] = true if cut
        fields
      end

      # The steps, in order; a line that does not parse (a write cut by a crash) is skipped.
      def steps
        return [] unless exist?

        File.foreach(path).filter_map do |line|
          step = JSON.parse(line)
          step if step.is_a?(Hash) && step["id"].is_a?(Integer)
        rescue JSON::ParserError
          nil
        end
      end

      # A stored text: inline, or read back from its blob.
      def text(step, key)
        return step[key].to_s if step.key?(key)
        return "" unless step["#{key}_ref"]

        blobs.get(step["#{key}_ref"]).force_encoding(Encoding::UTF_8).scrub
      rescue JournalCorrupt => e
        "(not available: #{e.message})"
      end

      # The steps after id that the guest may read, as plain data: the person's prompts and the tool calls that only
      # touched the project (rax-memory.md 7). Texts are cut at GUEST_TEXT bytes, and one call sends at most
      # GUEST_BATCH bytes; the rest follows with the next turn.
      GUEST_TEXT = 256 << 10
      GUEST_BATCH = 8 << 20

      def guest_steps(after)
        sent = 0
        steps.select { _1["id"] > after && _1["inside"] }.each_with_object([]) do |s, out|
          texts = s["kind"] == "tool" ? { "input" => text(s, "in"), "output" => text(s, "out") } : { "text" => text(s, "text") }
          texts.transform_values! { _1.bytesize > GUEST_TEXT ? _1.byteslice(0, GUEST_TEXT).scrub : _1 }
          size = texts.values.sum(&:bytesize)
          break out if sent.positive? && sent + size > GUEST_BATCH

          sent += size
          out << { "id" => s["id"], "at" => s["at"], "kind" => s["kind"], "tool" => s["tool"], "target" => s["target"],
                   "bytes" => s["bytes"], "error" => s["error"] == true, **texts }
        end
      end

      private

      def last_id(file)
        size = file.size
        return 0 if size.zero?

        file.seek([size - 65_536, 0].max)
        tail = file.read.to_s.force_encoding(Encoding::BINARY)
        line = tail.split("\n").reverse.find { _1.start_with?("{") }
        line ? Integer(JSON.parse(line)["id"]) : 0
      rescue JSON::ParserError, ArgumentError, TypeError
        File.foreach(path).count
      end
    end

    module_function

    # Records one hook event (its JSON as Claude Code sends it). Returns the step, or nil when the event is not one
    # the record keeps or recording is off.
    def record(input, home:, clock: -> { Time.now })
      return nil unless input.is_a?(Hash)

      cwd = input["cwd"].is_a?(String) && File.directory?(input["cwd"]) ? input["cwd"] : Dir.pwd
      project = Store.project_root(cwd)
      log = Log.new(Store.new(home, project))
      return nil if log.off?

      step = step_for(input, log, project, cwd)
      return nil unless step

      log.append({ "at" => clock.call.utc.strftime("%FT%T.%LZ"), "session" => input["session_id"].to_s[0, 100],
                   **step })
    end

    def step_for(input, log, project, cwd)
      case input["hook_event_name"]
      when "UserPromptSubmit"
        { "kind" => "prompt", "inside" => true, **log.text_fields("text", input["prompt"]) }
      when "PostToolUse", "PostToolUseFailure"
        tool = input["tool_name"].to_s[0, 100]
        tool_input = input["tool_input"].is_a?(Hash) ? input["tool_input"] : {}
        failed = input["hook_event_name"] == "PostToolUseFailure"
        output = failed ? input["error"] || input["tool_response"] : input["tool_response"]
        out = output_text(output)
        { "kind" => "tool", "tool" => tool, "use" => input["tool_use_id"].to_s[0, 100],
          "target" => target(tool, tool_input).delete_prefix("#{project}/"), "inside" => inside?(tool, tool_input, project, cwd), "error" => failed,
          "bytes" => out.bytesize, **log.text_fields("in", JSON.generate(tool_input)), **log.text_fields("out", out) }
      when "PreCompact"
        { "kind" => "compact", "trigger" => input["trigger"].to_s[0, 20], "inside" => false }
      when "PostCompact"
        { "kind" => "compacted", "trigger" => input["trigger"].to_s[0, 20], "inside" => false,
          **log.text_fields("text", input["compact_summary"]) }
      end
    end

    # What the model saw of a tool's result, as text.
    def output_text(response)
      case response
      when String then response
      when Array then response.map { _1.is_a?(Hash) ? (_1["text"] || JSON.generate(_1)).to_s : _1.to_s }.join("\n")
      when Hash
        if response.key?("stdout") || response.key?("stderr")
          [response["stdout"], response["stderr"]].map(&:to_s).reject(&:empty?).join("\n")
        elsif response["file"].is_a?(Hash) && response["file"]["content"].is_a?(String)
          response["file"]["content"]
        elsif response["content"].is_a?(String)
          response["content"]
        elsif response["filenames"].is_a?(Array)
          response["filenames"].join("\n")
        else
          JSON.generate(response)
        end
      when nil then ""
      else response.to_s
      end
    end

    def target(tool, input)
      value = PATH_KEYS.map { input[_1] }.find { _1.is_a?(String) } if PATH_TOOLS.include?(tool)
      value ||= %w[command pattern url query description prompt].map { input[_1] }.find { _1.is_a?(String) }
      Terminal.sanitize(value.to_s.gsub(/\s+/, " "))[0, 200]
    end

    # True when the tool read or wrote only inside the project: its path, or the working directory for Grep and Glob
    # without one, resolves inside it. Every other tool (a shell command, the web) is outside: what it returned
    # cannot be traced to the project.
    def inside?(tool, input, project, cwd)
      return false unless PATH_TOOLS.include?(tool)

      path = PATH_KEYS.map { input[_1] }.find { _1.is_a?(String) && !_1.empty? }
      return false if path.nil? && !%w[Grep Glob LS].include?(tool)

      within?(File.expand_path(path || ".", cwd), project)
    end

    def within?(path, project)
      real = if File.exist?(path) then File.realpath(path)
             elsif File.directory?(File.dirname(path)) then File.join(File.realpath(File.dirname(path)), File.basename(path))
             else return false
             end
      real == project || real.start_with?("#{project}/")
    rescue SystemCallError
      false
    end
  end
end
