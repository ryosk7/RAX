# frozen_string_literal: true

require "optparse"
require "rax/model"
require "rax/session"
require "rax/terminal"
require "rax/apply"

module Rax
  # `rax run` (design C8, D-0010): RAX's own loop. A local model writes Ruby in ```ruby blocks; each reply's
  # blocks become one turn of the same session machinery the plugin uses, and the observation goes back as the
  # next user message. A reply without a ruby block is the answer.
  class Loop
    SYSTEM = <<~TEXT
      You work in a persistent Ruby session (CRuby #{RUBY_VERSION}). To act, reply with Ruby code in one ```ruby
      fenced block; it runs at the top level of the session, and you get back an observation: the value of the
      last expression (as inspect, cut at 2000 characters), the output, what the code defined, and errors with
      their line. Locals, methods and classes stay for your next blocks. The working directory is the project
      (read-only); write files only under SCRATCH. There is no network and no subprocess.
      To change the project, write each new or changed file to SCRATCH.join("out", path) (path relative to the
      project) and put each path to delete on its own line in SCRATCH.join("out.delete"); the person reviews these
      after you finish and applies them.
      Keep data in Ruby and look at summaries (sizes, the first few items) instead of printing everything.
      When the task is done, reply with your final answer and no ruby block.
    TEXT

    FENCE = /^```ruby[ \t]*\n(.*?)^```[ \t]*$/m

    Result = Data.define(:answer, :stop, :model_calls, :usage, :turns)

    def initialize(session:, model:, max_calls: 10, max_output_tokens: 1024, options: {}, system: SYSTEM,
                   on_event: nil)
      @session = session
      @model = model
      @max_calls = max_calls
      @max_output_tokens = max_output_tokens
      @options = options
      @system = system
      @on_event = on_event
    end

    # The code of a reply's ruby blocks, joined into one turn, or nil when there is none.
    def self.code_of(text)
      blocks = text.to_s.scan(FENCE).map { _1.first.chomp }
      blocks.empty? ? nil : blocks.join("\n")
    end

    def run(task)
      messages = [{ "role" => "user", "content" => task }]
      usage = { "input" => 0, "cached_input" => 0, "output" => 0 }
      turns = []
      @max_calls.times do |i|
        response = @model.complete(ModelRequest.new(system: @system, messages: messages.dup,
                                                     max_output_tokens: @max_output_tokens, options: @options))
        usage.each_key { |k| usage[k] += response.usage.fetch(k, 0).to_i }
        messages << { "role" => "assistant", "content" => response.text }
        event(:reply, response.text)
        code = self.class.code_of(response.text)
        return Result.new(answer: response.text, stop: "finished", model_calls: i + 1, usage: usage, turns: turns) unless code

        reply = @session.run(code)
        turns << (reply.text[/^turn \d+ (\w+)/, 1] || "unknown")
        event(:observation, reply.text)
        messages << { "role" => "user", "content" => reply.text }
      end
      Result.new(answer: messages.reverse.find { _1["role"] == "assistant" }&.dig("content"), stop: "budget",
                 model_calls: @max_calls, usage: usage, turns: turns)
    rescue ModelError => e
      Result.new(answer: e.message, stop: "model_error", model_calls: messages.count { _1["role"] == "assistant" } + 1,
                 usage: usage, turns: turns)
    end

    def event(kind, text) = @on_event&.call(kind, text)

    # rax run --base-url http://127.0.0.1:8080/v1 --model NAME "task"   (a local OpenAI-compatible server)
    # rax run --claude opus "task"                                     (claude -p as the model, D-0019)
    def self.cli(argv)
      opts = { base_url: ENV["RAX_BASE_URL"], model: ENV["RAX_MODEL"], max_calls: 10, max_output_tokens: 1024 }
      parser = OptionParser.new do |o|
        o.banner = "usage: rax run (--base-url URL --model NAME | --claude MODEL) [options] TASK"
        o.on("--base-url URL", "an OpenAI-compatible server (http only on loopback)") { opts[:base_url] = _1 }
        o.on("--model NAME", "the server's model id") { opts[:model] = _1 }
        o.on("--claude MODEL", "use claude -p, on your Claude Code login, as the model") { opts[:claude] = _1 }
        o.on("--max-calls N", Integer) { opts[:max_calls] = _1 }
        o.on("--max-output-tokens N", Integer) { opts[:max_output_tokens] = _1 }
        o.on("--yes", "apply the changes the run stages without asking") { opts[:yes] = true }
      end
      task = parser.parse(argv).join(" ")
      if (opts[:claude].nil? && (opts[:base_url].nil? || opts[:model].nil?)) || task.empty?
        warn parser.help
        return 2
      end
      if opts[:claude]
        require "rax/model/claude_code"
        model = Model::ClaudeCode.new(model: opts[:claude])
      else
        require "rax/model/openai_compatible"
        model = Model::OpenAICompatible.new(base_url: opts[:base_url], model: opts[:model])
      end
      session = Session.new(project: Store.project_root(Dir.pwd))
      show = ->(kind, text) { $stderr.puts("#{kind == :reply ? '--- model' : '--- ruby'}\n#{Terminal.sanitize(text)}") }
      result = new(session: session, model: model, max_calls: opts[:max_calls],
                   max_output_tokens: opts[:max_output_tokens], on_event: show).run(task)
      cost = model.respond_to?(:cost_usd) ? format(", %.4f USD reported", model.cost_usd) : ""
      $stderr.puts("--- #{result.stop}: #{result.model_calls} model calls, #{result.usage['input']} input " \
                   "(#{result.usage['cached_input']} cached) and #{result.usage['output']} output tokens#{cost}")
      puts Terminal.sanitize(result.answer.to_s)
      Apply.confirm_and_apply(project: session.store.project, scratch: session.scratch, yes: opts[:yes])
      result.stop == "finished" ? 0 : 1
    ensure
      model.close if model.respond_to?(:close)
      session&.close
    end
  end
end
