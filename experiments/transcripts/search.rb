# The bound of answering a search with Ruby (docs/design/ruby-behind.md 7). In Claude Code transcripts, a search
# episode starts at a model call that searches (Grep, Glob, or a Bash grep/rg/git grep/find) and goes on while the
# following calls only search or read (Read, or Bash cat/sed -n/head/tail/nl). The calls after the first are what an
# answer given with the search could save at most. Weighted cost of a call: new input 1, cache write 1.25, cache
# read 0.1, output 5. Reads only.
#   TRANSCRIPTS=dir ruby experiments/transcripts/search.rb
require "json"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))
SEARCH = /\A\s*(cd \S+\s*(&&|;)\s*)?(rg|grep|git grep|find|ls -R)\b/
READ = /\A\s*(cd \S+\s*(&&|;)\s*)?(cat|sed -n|head|tail|nl|wc)\b/
IDENT = /\b(def |class |module )?[A-Za-z_][A-Za-z0-9_]*[?!]?/

def kind(use)
  case use["name"]
  when "Grep", "Glob" then :search
  when "Read" then :read
  when "Bash"
    cmd = use.dig("input", "command").to_s
    return :search if cmd.match?(SEARCH)
    return :read if cmd.match?(READ)

    :other
  else :other
  end
end

def ruby_use?(use)
  JSON.generate(use["input"]).match?(/\.rb\b|--include=?\S*rb|type[ =]ruby|-t ?rb|\.rb"/)
end

totals = Hash.new(0.0)
counts = Hash.new(0)
sessions = 0
Dir.glob("#{ROOT}/**/*.jsonl").each do |path|
  calls = {}
  order = []
  File.foreach(path) do |line|
    j = JSON.parse(line) rescue next
    next unless j["type"] == "assistant" && j["message"].is_a?(Hash)

    m = j["message"]
    c = calls[m["id"]] ||= (order << m["id"]; { uses: [], u: nil })
    Array(m["content"]).each { |b| c[:uses] << b if b.is_a?(Hash) && b["type"] == "tool_use" }
    c[:u] = m["usage"] if m["usage"]
  end
  list = order.map { calls[_1] }.select { _1[:u] }
  next if list.empty?

  ruby = list.any? { |c| c[:uses].any? { ruby_use?(_1) } }
  sessions += 1 if ruby
  key = ruby ? "ruby" : "other"
  episode = nil
  list.each do |c|
    u = c[:u]
    cost = u["input_tokens"].to_i + 1.25 * u["cache_creation_input_tokens"].to_i + 0.1 * u["cache_read_input_tokens"].to_i +
           5 * u["output_tokens"].to_i
    totals[key] += cost
    kinds = c[:uses].map { kind(_1) }
    counts["#{key} calls"] += 1
    if kinds.include?(:search)
      counts["#{key} search calls"] += 1
      totals["#{key} search calls"] += cost
    end
    if episode && !kinds.empty? && kinds.all? { %i[search read].include?(_1) }
      counts["#{key} follow-up calls"] += 1
      totals["#{key} follow-up"] += cost
    elsif kinds.include?(:search)
      episode = true
      counts["#{key} episodes"] += 1
      next
    else
      episode = nil
    end
    episode = true if kinds.include?(:search)
  end
end

puts "sessions that touch Ruby files: #{sessions}"
%w[ruby other].each do |k|
  t = totals[k]
  next if t.zero?

  printf "%s: %d calls; search calls %d (%.1f%% of cost); search episodes %d; follow-up search/read calls %d " \
         "(%.1f%% of cost)\n", k, counts["#{k} calls"], counts["#{k} search calls"], 100 * totals["#{k} search calls"] / t,
         counts["#{k} episodes"], counts["#{k} follow-up calls"], 100 * totals["#{k} follow-up"] / t
end
