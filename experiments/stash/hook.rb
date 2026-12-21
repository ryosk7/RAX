# A PostToolUse hook that puts large tool results into Ruby's keeping and gives the model a shorter form (docs/design/
# ruby-behind.md 24). Claude Code sends `updatedToolOutput` to the model in place of the tool's output when it has the
# tool's own shape (section 23).
#   Read of a whole file of 8,000 characters or more: the file stays on disk; the model gets an outline (for Ruby,
#   from Prism: every class, module, def and constant with its lines; for Markdown, the headings; otherwise the first
#   lines) and reads the lines it needs with offset and limit.
#   Bash output of 8,000 characters or more: the whole output is kept in .rax/stash/<id>.txt in the project; the model
#   gets its first and last lines, up to 60 lines that report errors or failures (with the line after a heading
#   that ends in a colon, as minitest's "1) Failure:"), and the path.
# Everything else passes unchanged. Each replacement is appended to .rax/stash/log.jsonl.
#   settings: {"hooks": {"PostToolUse": [{"matcher": "Read|Bash", "hooks": [{"type": "command",
#              "command": "ruby experiments/stash/hook.rb"}]}]}}
require "json"
require "prism"
require "fileutils"

module Stash
  LIMIT = 8_000
  HEAD = 40
  TAIL = 20
  MARKED = 60

  module_function

  def outline_ruby(text)
    rows = []
    walk = lambda do |node, depth|
      case node
      when Prism::ClassNode, Prism::ModuleNode
        kind = node.is_a?(Prism::ClassNode) ? "class" : "module"
        rows << [node.location.start_line, node.location.end_line, depth, "#{kind} #{node.constant_path.slice}"]
        node.body&.compact_child_nodes&.each { walk.(_1, depth + 1) }
        return
      when Prism::SingletonClassNode
        rows << [node.location.start_line, node.location.end_line, depth, "class << #{node.expression.slice}"]
        node.body&.compact_child_nodes&.each { walk.(_1, depth + 1) }
        return
      when Prism::DefNode
        recv = node.receiver ? "#{node.receiver.slice}." : ""
        params = node.parameters ? "(#{node.parameters.slice.gsub(/\s+/, " ")[0, 100]})" : ""
        rows << [node.location.start_line, node.location.end_line, depth, "def #{recv}#{node.name}#{params}"]
        return
      when Prism::ConstantWriteNode
        rows << [node.location.start_line, node.location.end_line, depth, "#{node.name} = #{node.value.slice.lines.first.strip[0, 60]}"]
        return
      when Prism::CallNode
        if node.receiver.nil? && %i[attr_reader attr_accessor attr_writer include extend private module_function
                                    define_method].include?(node.name)
          rows << [node.location.start_line, node.location.end_line, depth, node.slice.lines.first.strip[0, 80]]
          return
        end
      end
      node.compact_child_nodes.each { walk.(_1, depth) }
    end
    walk.(Prism.parse(text).value, 0)
    rows.map { |a, b, d, s| "#{a == b ? "L#{a}" : "L#{a}-#{b}"}  #{'  ' * d}#{s}" }
  end

  def outline_markdown(text)
    text.lines.each_with_index.filter_map { |l, i| "L#{i + 1}  #{l.chomp}" if l.start_with?("#") }
  end

  def read(input, response)
    file = response["file"]
    return unless file.is_a?(Hash) && file["content"].is_a?(String)
    return if input["offset"] || input["limit"] || file["content"].size < LIMIT

    path = file["filePath"].to_s
    text = file["content"]
    rows = case File.extname(path)
           when ".rb" then outline_ruby(text)
           when ".md" then outline_markdown(text)
           else []
           end
    rows = text.lines.first(HEAD).each_with_index.map { |l, i| "L#{i + 1}  #{l.chomp}" } if rows.empty?
    head = "[RAX] Not the file's text: #{path} has #{text.lines.size} lines (#{text.size} characters), kept on disk " \
           "unchanged. Below is its outline, with the lines of each part. Read the lines you need with offset and limit."
    content = ([head] + rows).join("\n") + "\n"
    [response.merge("file" => file.merge("content" => content, "numLines" => rows.size + 1, "startLine" => 1)),
     { kind: "read", path:, chars: text.size, shown: content.size }]
  end

  def bash(input, response, dir, id)
    out = response["stdout"]
    return unless out.is_a?(String) && out.size >= LIMIT

    stash = File.join(dir, ".rax", "stash")
    keep(stash)
    rel = ".rax/stash/#{id}.txt"
    File.write(File.join(dir, rel), out)
    lines = out.lines
    middle = lines[HEAD...-TAIL].to_a
    marked = middle.each_with_index.flat_map do |l, i|
      next [] unless l.match?(/error|fail|exception|warning|expected/i)

      # A heading such as "12) Failure:" names its subject on the next line.
      [i, (i + 1 if l.rstrip.end_with?(":") && i + 1 < middle.size)].compact
    end.uniq.first(MARKED).map { "#{HEAD + _1 + 1}: #{middle[_1].chomp[0, 200]}" }
    shown = lines.first(HEAD).join +
            "\n[RAX] #{lines.size} lines (#{out.size} characters); all of it is in #{rel}. Shown: the first #{HEAD}, " \
            "the last #{TAIL}#{marked.empty? ? '' : ', and these lines from between that report errors or failures'}. Read that " \
            "file with offset and limit, or search it with Grep.\n" +
            (marked.empty? ? "" : marked.join("\n") + "\n") + "...\n" + lines.last(TAIL).join
    [response.merge("stdout" => shown), { kind: "bash", command: input["command"].to_s[0, 200], chars: out.size, shown: shown.size }]
  end

  # The stash folder, ignored by git.
  def keep(stash)
    FileUtils.mkdir_p(stash)
    File.write(File.join(stash, ".gitignore"), "*\n") unless File.exist?(File.join(stash, ".gitignore"))
  end

  def main(io)
    inp = JSON.parse(io.read)
    dir = inp["cwd"].to_s
    replaced = case inp["tool_name"]
               when "Read" then read(inp["tool_input"] || {}, inp["tool_response"] || {})
               when "Bash" then bash(inp["tool_input"] || {}, inp["tool_response"] || {}, dir, inp["tool_use_id"].to_s[/\w+/])
               end
    return unless replaced

    out, note = replaced
    log = File.join(dir, ".rax", "stash", "log.jsonl")
    keep(File.dirname(log))
    File.open(log, "a") { _1.puts(JSON.generate(note.merge(session: inp["session_id"], id: inp["tool_use_id"]))) }
    puts JSON.generate(hookSpecificOutput: { hookEventName: "PostToolUse", updatedToolOutput: out })
  end
end

Stash.main($stdin) if $PROGRAM_NAME == __FILE__
