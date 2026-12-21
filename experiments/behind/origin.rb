# Where did the wrong value come from (docs/design/ruby-behind.md 11)? For a failing assertion, the part of the actual
# value that the expected one does not have; the failing test is run again under TracePoint (origin_trace.rb), and
# the first of the project's methods that returned or raised something with that part is shown whole (Prism), as is
# every method of the failure's backtrace in the project's code. Free check over the fast tasks.
#   BEHIND_FAST=1 ruby experiments/behind/origin.rb
require "json"
require "open3"
require "tmpdir"
require_relative "explain"

module Origin
  TRACER = File.join(__dir__, "origin_trace.rb")
  TOKEN = /[A-Za-z0-9_+\-.:]{3,}/

  module_function

  def difference(body)
    e, a =
      if (m = body.match(/Expected: (.+)\n\s+Actual: (.+)/)) then [m[1], m[2]]
      elsif (m = body.match(/Expected (".*?") to include (".*?")/m)) then [m[2], m[1]]
      elsif (m = body.match(/--- expected\n\+\+\+ actual\n@@.*\n-(.*)\n\+(.*)/)) then [m[1], m[2]]
      end
    return [] unless a

    (a.scan(TOKEN) - e.scan(TOKEN)).uniq
  end

  def text(output, project, ruby)
    parts = []
    output.scan(Explain::FAILURE).first(Explain::MAX_TESTS).each do |klass, name, file, _line, body|
      file ||= body[%r{(test/\S+_test\.rb):\d+}, 1] || Dir.glob("test/**/*_test.rb", base: project).find { File.read(File.join(project, _1)).include?("def #{name}") }
      sites = body.scan(%r{((?:core/lib|lib|app)/\S+?\.rb):(\d+)}).map { [_1, _2.to_i] }.uniq
      diff = difference(body)
      unless diff.empty? || file.nil?
        events = run(project, ruby, file, name)
        hit = events.find { |_, _, _, v| diff.any? { v.include?(_1) } }
        sites.unshift(hit[1].split(":").then { [_1, _2.to_i] }) if hit
      end
      sites.each do |f, l|
        d = Explain.def_at(project, f, l) or next
        parts << Explain.show(project, f, d, nil, l)
      end
    end
    parts.uniq.first(Explain::MAX_METHODS).join("\n")
  end

  def run(project, ruby, file, name)
    Dir.mktmpdir do |dir|
      out = File.join(dir, "t.json")
      env = { "RAX_TRACE_ROOT" => project, "RAX_TRACE_OUT" => out }
      Open3.capture2e(env, "timeout", "60", ruby, "-W0", "-Itest", "-Icore/lib", "-Ilib", "-r#{TRACER}", file,
                      "-n", "/\\A#{Regexp.escape(name)}\\z/", chdir: project)
      File.file?(out) ? JSON.parse(File.read(out)) : []
    end
  end
end

if $PROGRAM_NAME == __FILE__
  require_relative "run"
  rows = Behind.mutations.map do |m|
    root = Dir.mktmpdir("rax-origin-")
    dir = Behind.project(root, m)
    out, = Open3.capture2e("make", "verify", "RUBY=#{Behind::STOCK_RUBY}", chdir: dir)
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    text = Origin.text(out, dir, Behind::STOCK_RUBY)
    secs = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0).round(1)
    shown = text.scan(/^(\S+\.rb):(\d+)-(\d+)/).map { [_1, _2.to_i.._3.to_i] }
    first = shown.index { |f, r| f == m["file"] && r.cover?(m["line"]) }
    FileUtils.rm_rf(root)
    { id: m["id"], target: "#{m['file']}:#{m['line']}", at: first&.+(1), methods: shown.size, bytes: text.bytesize, seconds: secs }
  end
  rows.each { puts JSON.generate(_1) }
  puts "mutated line shown: #{rows.count { _1[:at] }}/#{rows.size}, first: #{rows.count { _1[:at] == 1 }}; " \
       "bytes median #{rows.map { _1[:bytes] }.sort[rows.size / 2]}"
end
