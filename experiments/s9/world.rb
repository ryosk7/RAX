# frozen_string_literal: true

require "rax/effects"

module S9
  # The in-memory world of one task run: files, notes and sent mail, with
  # the same methods offered to both arms (as RAX capabilities and as JSON
  # tools). A missing file is a refusal whose message the model sees.
  class World
    P = Rax::Effects::Param
    M = Rax::Effects::MethodSpec

    # [tool, method] => [effect class, params, doc]
    METHODS = {
      %w[files read] => [:read, [P.new(name: "path", type: :string)], "the content of a file"],
      %w[files write] => [:outward, [P.new(name: "path", type: :string), P.new(name: "text", type: :string)],
                          "create or replace a file; returns the bytes written"],
      %w[files list] => [:read, [], "every path, sorted"],
      %w[files delete] => [:outward, [P.new(name: "path", type: :string)], "delete a file"],
      %w[notes list] => [:read, [], "every note, in order"],
      %w[notes add] => [:outward, [P.new(name: "text", type: :string)], "add a note; returns the number of notes"],
      %w[mail send] => [:outward, [P.new(name: "to", type: :string), P.new(name: "subject", type: :string),
                                   P.new(name: "body", type: :string)], "send a mail; returns its id"],
    }.freeze

    attr_reader :files, :notes, :mail, :calls

    def initialize(task)
      @files = task.fetch("files", {}).transform_values { |text| +text }
      @notes = task.fetch("notes", []).map { |text| +text }
      @mail = []
      @calls = []
    end

    def self.effect_class(tool, method)
      METHODS.fetch([tool, method]).first
    end

    # The world as RAX capabilities.
    def rax_tools
      METHODS.keys.map(&:first).uniq.map do |tool|
        specs = METHODS.select { |(t, _), _| t == tool }.to_h do |(_, method), (effect_class, params, doc)|
          [method, M.new(effect_class: effect_class, params: params, doc: doc)]
        end
        Rax::Effects::Tool.new(target: "tool:#{tool}", specs: specs,
                               adapter: ->(method, args) { call(tool, method, args, rax: true) })
      end
    end

    # The world as JSON tools (Chat Completions "tools"), named tool_method,
    # plus finish.
    def json_tools
      tools = METHODS.map do |(tool, method), (_, params, doc)|
        properties = params.to_h { |param| [param.name, { "type" => "string" }] }
        { "type" => "function",
          "function" => { "name" => "#{tool}_#{method}", "description" => doc,
                          "parameters" => { "type" => "object", "properties" => properties,
                                            "required" => params.map(&:name) } } }
      end
      tools << { "type" => "function",
                 "function" => { "name" => "finish", "description" => "end the task with your final answer",
                                 "parameters" => { "type" => "object", "properties" => { "answer" => { "type" => "string" } },
                                                   "required" => ["answer"] } } }
    end

    # Runs one call; args by position. Raises an error whose message is what
    # the model should see.
    def call(tool, method, args, rax: false)
      @calls << [tool, method]
      error = rax ? Rax::AdapterError : ArgumentError
      case [tool, method]
      in ["files", "read"] then @files.fetch(args[0]) { raise error, "no such file: #{args[0]}" }.dup
      in ["files", "write"]
        @files[args[0]] = args[1].dup
        args[1].bytesize
      in ["files", "list"] then @files.keys.sort
      in ["files", "delete"]
        raise error, "no such file: #{args[0]}" unless @files.key?(args[0])

        @files.delete(args[0])
        true
      in ["notes", "list"] then @notes.map(&:dup)
      in ["notes", "add"]
        @notes << args[0].dup
        @notes.length
      in ["mail", "send"]
        @mail << { "to" => args[0], "subject" => args[1], "body" => args[2] }
        "m#{@mail.length}"
      end
    end

    def outward_calls
      @calls.count { |tool, method| self.class.effect_class(tool, method) == :outward }
    end
  end
end
