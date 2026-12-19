# frozen_string_literal: true

require "json"

module C8
  # The in-memory world of one task (PROTOCOL.md): files, notes and sent mail, with the same methods in both arms.
  # The JSON arm calls this World on the host; the RAX arm defines GUEST_WORLD inside the guest.
  class World
    # [tool, method] => parameter names, doc
    METHODS = {
      %w[files read] => [%w[path], "the content of a file"],
      %w[files write] => [%w[path text], "create or replace a file; returns the bytes written"],
      %w[files list] => [[], "every path, sorted"],
      %w[files delete] => [%w[path], "delete a file"],
      %w[notes list] => [[], "every note, in order"],
      %w[notes add] => [%w[text], "add a note; returns the number of notes"],
      %w[mail send] => [%w[to subject body], "send a mail; returns its id"],
    }.freeze

    attr_reader :files, :notes, :mail

    def initialize(files:, notes:, mail: [])
      @files = files.transform_values { +_1 }
      @notes = notes.map { +_1 }
      @mail = mail
    end

    def self.for_task(task) = new(files: task.fetch("files", {}), notes: task.fetch("notes", []))

    def json_tools
      tools = METHODS.map do |(tool, method), (params, doc)|
        { "type" => "function",
          "function" => { "name" => "#{tool}_#{method}", "description" => doc,
                          "parameters" => { "type" => "object", "properties" => params.to_h { [_1, { "type" => "string" }] },
                                            "required" => params } } }
      end
      tools << { "type" => "function",
                 "function" => { "name" => "finish", "description" => "end the task with your final answer",
                                 "parameters" => { "type" => "object", "properties" => { "answer" => { "type" => "string" } },
                                                   "required" => ["answer"] } } }
    end

    def call(tool, method, args)
      case [tool, method]
      in ["files", "read"] then @files.fetch(args[0]) { raise ArgumentError, "no such file: #{args[0]}" }.dup
      in ["files", "write"]
        @files[args[0]] = args[1].dup
        args[1].bytesize
      in ["files", "list"] then @files.keys.sort
      in ["files", "delete"]
        raise ArgumentError, "no such file: #{args[0]}" unless @files.key?(args[0])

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
  end

  # The same world as Ruby in the guest, defined by one turn before the model's first call.
  GUEST_WORLD = <<~'RUBY'
    class WorldFiles
      def initialize(h) = @h = h
      def read(path) = @h.fetch(path) { raise ArgumentError, "no such file: #{path}" }.dup
      def write(path, text)
        @h[path.to_s] = text.to_s.dup
        text.to_s.bytesize
      end
      def list = @h.keys.sort
      def delete(path)
        raise ArgumentError, "no such file: #{path}" unless @h.key?(path)

        @h.delete(path)
        true
      end
      def to_h = @h
      def inspect = "#<files: #{@h.size} files>"
    end
    class WorldNotes
      def initialize(a) = @a = a
      def list = @a.map(&:dup)
      def add(text)
        @a << text.to_s.dup
        @a.length
      end
      def to_a = @a
      def inspect = "#<notes: #{@a.size} notes>"
    end
    class WorldMail
      def initialize = @sent = []
      def send(to, subject, body)
        @sent << { "to" => to.to_s, "subject" => subject.to_s, "body" => body.to_s }
        "m#{@sent.length}"
      end
      def sent = @sent
      def inspect = "#<mail: #{@sent.size} sent>"
    end
  RUBY

  WORLD_PROMPT = <<~TEXT
    The task's world is in three objects in the session:
    - files: files.read(path) -> String, files.write(path, text) -> bytes written, files.list -> sorted paths,
      files.delete(path)
    - notes: notes.list -> Array of String, notes.add(text) -> number of notes
    - mail: mail.send(to, subject, body) -> mail id
    Work with these objects, not the file system.
  TEXT

  # One turn, before the model's first call: the classes and the task's data.
  def self.world_turn(task)
    files = JSON.generate(task.fetch("files", {}))
    notes = JSON.generate(task.fetch("notes", []))
    "#{GUEST_WORLD}files = WorldFiles.new(JSON.parse(#{files.inspect}))\n" \
      "notes = WorldNotes.new(JSON.parse(#{notes.inspect}))\nmail = WorldMail.new\nnil"
  end

  EXPORT_TURN = "File.write(SCRATCH.join('world.json'), JSON.generate('files' => files.to_h, 'notes' => notes.to_a, " \
                "'mail' => mail.sent)); nil"
end
