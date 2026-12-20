# The free checks of rax-memory.md 8: feeds each long transcript through the record (as the hooks would have), builds
# the index at the points where a 100,000-token window would have compacted, and reports its size; then replays the
# transcripts with that size as the handover. Reads the transcripts; writes only to a temporary RAX home.
require "json"
require "tmpdir"
require "fileutils"
$LOAD_PATH.unshift(File.expand_path("../../core/lib", __dir__))
require "rax/work_index"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))
WINDOW = 100_000
BYTES_PER_TOKEN = 3.0 # the index mixes English, paths and the person's prompts in other languages
SUMMARY = 2_000 # tokens Claude Code's short summary is assumed to take next to the index

def events(path)
  File.foreach(path).filter_map do |line|
    next unless line.include?('"type":"assistant"') || line.include?('"type":"user"')

    JSON.parse(line) rescue nil
  end
end

# One transcript through the record; yields at each call with its recorded input tokens.
def replay(path, home, project)
  uses = {}
  seen = {}
  events(path).each do |j|
    content = j.dig("message", "content")
    if j["type"] == "user" && content.is_a?(String) && !j["isMeta"]
      Rax::Work.record({ "hook_event_name" => "UserPromptSubmit", "cwd" => project, "session_id" => "s",
                         "prompt" => content }, home: home)
    elsif j["type"] == "user" && content.is_a?(Array)
      content.each do |c|
        next unless c.is_a?(Hash) && c["type"] == "tool_result" && uses[c["tool_use_id"]]

        name, input = uses[c["tool_use_id"]]
        Rax::Work.record({ "hook_event_name" => c["is_error"] ? "PostToolUseFailure" : "PostToolUse", "cwd" => project,
                           "session_id" => "s", "tool_name" => name, "tool_input" => input,
                           "tool_response" => c["content"], "error" => c["content"].to_s }, home: home)
      end
    elsif j["type"] == "assistant"
      Array(content).each { |c| uses[c["id"]] = [c["name"], c["input"] || {}] if c.is_a?(Hash) && c["type"] == "tool_use" }
      id = j.dig("message", "id")
      u = j.dig("message", "usage")
      next unless id && u && !seen[id]

      seen[id] = true
      yield u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i
    end
  end
end

sizes = []
recorded = 0
simulated = 0
bytes = 0
files = Dir.glob("#{ROOT}/#{ENV.fetch('PROJ', '*')}/**/*.jsonl")
files.each do |path|
  Dir.mktmpdir("rax-index-") do |tmp|
    project = File.join(tmp, "project")
    FileUtils.mkdir_p(File.join(project, ".git"))
    home = File.join(tmp, "home")
    log = Rax::Work::Log.new(Rax::Store.new(home, File.realpath(project)))
    first = nil
    base = nil
    start = nil
    replay(path, home, project) do |t|
      first ||= t
      recorded += t
      sim = base ? start + [t - base, 0].max : t
      if sim > WINDOW
        index = Rax::Work::Index.text(log, session: "s")
        tokens = (index.bytesize / BYTES_PER_TOKEN).round
        sizes << tokens
        simulated += sim # the compaction call
        base = t
        start = first + tokens + SUMMARY
        sim = start
      end
      simulated += sim
    end
    bytes += Dir.glob(File.join(home, "**", "*")).sum { File.file?(_1) ? File.size(_1) : 0 }
  end
end

sizes.sort!
pick = ->(q) { sizes.empty? ? 0 : sizes[(q * (sizes.size - 1)).round] }
puts "transcripts #{files.size}, compactions at #{WINDOW} tokens #{sizes.size}"
puts "index tokens: median #{pick.(0.5)}, 90th percentile #{pick.(0.9)}, max #{sizes.max.to_i} " \
     "(cap #{(Rax::Work::Index::CAP_BYTES / BYTES_PER_TOKEN).round} at #{BYTES_PER_TOKEN} bytes a token)"
puts format("input with the index as handover (+%d for the summary): %+.1f%% against the recorded %d",
            SUMMARY, 100.0 * (simulated - recorded) / recorded, recorded)
puts "record on disk: #{(bytes / 1e6).round(1)} MB"
