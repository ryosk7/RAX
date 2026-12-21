# The bound of Ruby working behind the agent (docs/design/ruby-behind.md): the cost of the model calls that each
# kind of fact, attached by a hook to the result the agent already gets, could make unneeded. Reads only. A call's
# cost is weighted by price relative to new input (cache write 1.25, cache read 0.1, output 5).
#   after_edit    calls that only run tests within 3 calls after an edit of a .rb file
#   after_read    calls that only search for a name defined in a .rb file read within the 3 calls before
#   after_fail    calls after a failed test until the next edit that only read, search or rerun tests
# Only sessions that edited .rb files count. TRANSCRIPTS=dir PROJ=glob ruby experiments/transcripts/behind.rb
require "json"

ROOT = File.expand_path(ENV.fetch("TRANSCRIPTS", "~/.claude/projects"))
TEST = /\b(make (verify|test)|rake( test)?\b|rspec|minitest|ruby -I\S*test|bin\/rails test|_test\.rb)/
SEARCH = /\A\s*(cd [^&;]+(&&|;)\s*)?(rg|grep|git grep)\b/
READ = /\A\s*(cd [^&;]+(&&|;)\s*)?(cat|sed -n|head|tail|nl)\b/

def kind(use)
  input = use["input"] || {}
  case use["name"]
  when "Edit", "Write", "MultiEdit" then input["file_path"].to_s.end_with?(".rb") ? :edit_rb : :edit
  when "Read" then input["file_path"].to_s.end_with?(".rb") ? :read_rb : :read
  when "Grep", "Glob" then :search
  when "Bash"
    cmd = input["command"].to_s
    if cmd.match?(TEST) then :test
    elsif cmd.match?(SEARCH) then :search
    elsif cmd.match?(READ) then cmd.include?(".rb") ? :read_rb : :read
    else :other
    end
  else :other
  end
end

def search_term(use)
  input = use["input"] || {}
  (input["pattern"] || input["command"].to_s[/(?:rg|grep)\s+(?:-\S+\s+)*["']?([A-Za-z_][\w:.?!]*)/, 1]).to_s
end

total = 0.0
bound = Hash.new(0.0)
count = Hash.new(0)
sessions = 0
Dir.glob("#{ROOT}/#{ENV.fetch('PROJ', '*')}/**/*.jsonl").each do |path|
  calls = {}
  order = []
  results = {}
  File.foreach(path) do |line|
    j = JSON.parse(line) rescue next
    case j["type"]
    when "assistant"
      m = j["message"] || {}
      c = calls[m["id"]] ||= (order << m["id"]; { uses: [], u: nil })
      Array(m["content"]).each { |b| c[:uses] << b if b.is_a?(Hash) && b["type"] == "tool_use" }
      c[:u] = m["usage"] if m["usage"]
    when "user"
      Array(j.dig("message", "content")).each do |r|
        next unless r.is_a?(Hash) && r["type"] == "tool_result"

        text = r["content"].is_a?(Array) ? r["content"].map { _1.is_a?(Hash) ? _1["text"].to_s : "" }.join : r["content"].to_s
        results[r["tool_use_id"]] = [r["is_error"] == true, text]
      end
    end
  end
  list = order.map { calls[_1] }.select { _1[:u] }
  next unless list.any? { |c| c[:uses].any? { kind(_1) == :edit_rb } }

  sessions += 1
  last_edit = -99
  reads = [] # [index, defined names]
  failing = false
  list.each_with_index do |c, i|
    u = c[:u]
    cost = u["input_tokens"].to_i + 1.25 * u["cache_creation_input_tokens"].to_i + 0.1 * u["cache_read_input_tokens"].to_i +
           5 * u["output_tokens"].to_i
    total += cost
    kinds = c[:uses].map { kind(_1) }
    unless kinds.empty?
      if kinds.all?(:test) && i - last_edit <= 3
        bound[:after_edit] += cost
        count[:after_edit] += 1
      end
      names = reads.select { i - _1[0] <= 3 }.flat_map(&:last)
      if kinds.all?(:search) && c[:uses].all? { |s| t = search_term(s); !t.empty? && names.any? { t.include?(_1) } }
        bound[:after_read] += cost
        count[:after_read] += 1
      end
      if failing && kinds.all? { %i[read read_rb search test].include?(_1) }
        bound[:after_fail] += cost
        count[:after_fail] += 1
      end
    end
    c[:uses].each do |s|
      case kind(s)
      when :edit_rb, :edit then last_edit = i
                                failing = false
      when :read_rb
        text = results.dig(s["id"], 1).to_s
        reads << [i, text.scan(/^\s*(?:\d+[\t→])?\s*(?:def (?:self\.)?|class |module )([A-Za-z_]\w*[?!]?)/).flatten.uniq.reject { _1.size < 4 }]
      when :test
        err, text = results[s["id"]]
        failing = err || text.to_s.match?(/[1-9]\d* (failures|errors)|Error:|FAIL/)
      end
    end
  end
end

puts "#{sessions} sessions that edited Ruby; weighted cost #{total.round}"
%i[after_edit after_read after_fail].each do |k|
  puts format("%-11s %5d calls, %.1f%% of the cost", k, count[k], 100 * bound[k] / total)
end
puts format("all three   %.1f%% (an upper bound: the attached facts cost tokens too)", 100 * bound.values.sum / total)
