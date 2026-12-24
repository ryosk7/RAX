# Which model calls only look (read, search, list), and how many input tokens they cost; chains of such calls in a
# row are what one call that looks at everything at once could fold. Reads only.
require "json"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))
LOOK_BASH = /\A\s*(cd [^&;]+(&&|;)\s*)?(rg|grep|cat|head|tail|sed -n|nl|wc|ls|find|tree|git (status|log|show|diff|grep)|r(?:ax|ws) ruby)\b/

def look?(name, input)
  return true if %w[Read Grep Glob].include?(name)
  return false unless name == "Bash"

  cmd = input["command"].to_s
  cmd.match?(LOOK_BASH) && !cmd.match?(/>\s*[^&\s]|\bsed -i\b|File\.(write|binwrite)|\brm\b|\bmv\b/)
end

input_total = 0
look_tokens = 0
chain_fold = 0 # tokens of every look call after the first in a chain of look calls
chains = Hash.new(0)
Dir.glob("#{ROOT}/#{ENV.fetch('PROJ', '*')}/**/*.jsonl").each do |path|
  calls = {} # id -> [tokens, [look?...]]
  order = []
  File.foreach(path) do |line|
    next unless line.include?('"type":"assistant"')

    j = JSON.parse(line) rescue next
    next unless j["type"] == "assistant"

    id = j.dig("message", "id")
    u = j.dig("message", "usage") or next
    unless calls[id]
      calls[id] = [u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i, []]
      order << id
    end
    Array(j.dig("message", "content")).each do |c|
      calls[id][1] << look?(c["name"], c["input"] || {}) if c.is_a?(Hash) && c["type"] == "tool_use"
    end
  end
  run = 0
  order.each do |id|
    tokens, looks = calls[id]
    input_total += tokens
    if looks.any? && looks.all?
      look_tokens += tokens
      chain_fold += tokens if run.positive?
      run += 1
    else
      chains[[run, 6].min] += 1 if run.positive?
      run = 0
    end
  end
  chains[[run, 6].min] += 1 if run.positive?
end

printf "input %d; calls that only look %d (%.1f%%); look calls after the first of a chain %d (%.1f%%)\n",
       input_total, look_tokens, 100.0 * look_tokens / input_total, chain_fold, 100.0 * chain_fold / input_total
puts "chains of look calls by length (6 = 6 or more): #{chains.sort.to_h}"
