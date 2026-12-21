# Free check of what the hook gives, before any model run (docs/design/ruby-behind.md 4): for each mutation, the
# failing `make verify` output goes through Rerun as the hook would see it, and this records whether the mutated line
# is among the suspects and at which rank, how long the hook took, and how many bytes it added.
#   ruby -Icore/lib experiments/behind/locate.rb
require "json"
require "rax/rerun"
require_relative "run"

WORKERS = 4
rows = []
lock = Mutex.new
queue = Behind.mutations.dup
WORKERS.times.map do
  Thread.new do
    while (m = lock.synchronize { queue.shift })
      root = Dir.mktmpdir("rax-locate-")
      dir = Behind.project(root, m)
      env = { "PATH" => [File.dirname(Behind::STOCK_RUBY), ENV["PATH"]].join(File::PATH_SEPARATOR) }
      out, = Open3.capture2e(env, "make", "verify", "RUBY=#{Behind::STOCK_RUBY}", chdir: dir)
      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      text = Rax::Rerun.context_for({ "tool_name" => "Bash", "cwd" => dir, "tool_input" => { "command" => "make verify" },
                                      "tool_response" => { "stdout" => out } }, env: env).to_s
      seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0).round(1)
      suspects = text.lines.grep(/\(failing \d+\/\d+, passing/).map { _1[/\A  (\S+:\d+)/, 1] }
      target = "#{m['file']}:#{m['line']}"
      row = { id: m["id"], target:, rank: suspects.index(target)&.+(1), suspects: suspects.size, seconds:,
              bytes: text.bytesize, raised: text.scan(/^  raised /).size }
      lock.synchronize { rows << row; warn JSON.generate(row) }
      FileUtils.rm_rf(root)
    end
  end
end.each(&:join)
rows.sort_by! { _1[:id] }
File.write(File.join(__dir__, "results", "locate.jsonl"), rows.map { JSON.generate(_1) }.join("\n") + "\n")
found = rows.count { _1[:rank] }
puts "mutated line among the suspects: #{found}/#{rows.size}; median hook time #{rows.map { _1[:seconds] }.sort[rows.size / 2]} s"
