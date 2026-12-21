# frozen_string_literal: true

require "json"
require "tmpdir"
require "rbconfig"

module Rax
  # Ruby behind the agent (docs/design/ruby-behind.md): when a test run the agent made through Bash shows minitest
  # failures, RAX reruns each failing test (at most MAX_TESTS) on its own with core/trace/trace.rb loaded, and puts what
  # TracePoint saw of the project's code next to the test output: where exceptions were raised and the locals there,
  # and the last calls with their arguments and return values. The agent keeps its tools and its loop; it only gets
  # facts it would otherwise look for. The rerun is the project's own test, run as the agent just ran it, outside the
  # box, and never more than once per failing test and call.
  module Rerun
    TEST_COMMAND = /\b(make\s+(verify|test)|rake(\s+test)?\b|ruby\s+(-\S+\s+)*\S*_test\.rb|minitest|bin\/rails\s+test)/
    FAILURE = /^\s*\d+\) (?:Failure|Error):\n(\S+)#(test_\S+?)(?: \[([^\]]+?):\d+\])?:\n((?:.+\n){0,20})/
    MAX_TESTS = 2
    TIMEOUT_S = 30
    MAX_BYTES = 3_000
    LINE = 240
    # Outside core/lib: they run in the project's test process, not in RAX.
    TRACE = File.expand_path("../../trace/trace.rb", __dir__)
    SPECTRUM = File.expand_path("../../trace/spectrum.rb", __dir__)
    SPECTRUM_TIMEOUT_S = 60
    SUSPECTS = 5
    CALLS = 6

    Failing = Data.define(:klass, :name, :file)

    module_function

    # The text to put next to the result, or nil.
    def context_for(input, env: ENV)
      return nil unless input["tool_name"] == "Bash"

      command = input.dig("tool_input", "command").to_s
      return nil unless command.match?(TEST_COMMAND)

      project = File.realpath(input["cwd"].to_s)
      output = output_text(input["tool_response"] || input["error"])
      failing = failures(output, project).first(MAX_TESTS)
      return nil if failing.empty?

      ruby = which("ruby", env) or return nil
      parts = [suspects(failing, project, ruby, env), *failing.filter_map { |f| report(f, trace(f, project, ruby, env)) }].compact
      return nil if parts.empty?

      text = "RAX reran the failing tests behind you, with Ruby's Coverage and TracePoint:\n#{parts.join("\n")}"
      text.bytesize > MAX_BYTES ? "#{text.byteslice(0, MAX_BYTES).scrub('')}\n(cut)" : text
    end

    def output_text(response)
      case response
      when Hash then [response["stdout"], response["stderr"]].compact.join("\n")
      else response.to_s
      end
    end

    # The failing tests the output names, with their files (from the location, else the backtrace).
    def failures(output, project)
      output.scan(FAILURE).filter_map do |klass, name, location, rest|
        file = location || rest[/^\s*(\S*_test\.rb):\d+/, 1] || rest[/(\S*_test\.rb):\d+/, 1]
        next unless file

        path = File.expand_path(file, project)
        next unless path.start_with?("#{project}/") && File.file?(path)

        Failing.new(klass:, name:, file: path.delete_prefix("#{project}/"))
      end.uniq
    end

    def which(name, env)
      env["PATH"].to_s.split(File::PATH_SEPARATOR).map { File.join(_1, name) }.find { File.executable?(_1) }
    end

    def load_paths(project)
      (%w[test lib] + Dir.glob("*/lib", base: project)).select { File.directory?(File.join(project, _1)) }
    end

    # Runs the failing tests' files whole with Coverage, and ranks the project's lines by how much more the failing
    # tests ran them than the passing ones (Ochiai: ef / sqrt(failing * (ef + ep))).
    def suspects(failing, project, ruby, env)
      tests = failing.map(&:file).uniq.flat_map do |file|
        run_child(project, ruby, env, "RAX_SPECTRUM_OUT", SPECTRUM, [file], SPECTRUM_TIMEOUT_S) || []
      end
      failed = tests.reject { _1["passed"] }
      return nil if failed.empty?
    
      ef = Hash.new(0)
      ep = Hash.new(0)
      failed.each { |t| t["lines"].each { ef[_1] += 1 } }
      tests.select { _1["passed"] }.each { |t| t["lines"].each { ep[_1] += 1 if ef.key?(_1) } }
      ranked = ef.keys.sort_by { |l| [-(ef[l] / Math.sqrt(failed.size * (ef[l] + ep[l]))), l] }.first(SUSPECTS)
      lines = ranked.map do |l|
        path, n = l.split(":")
        code = File.readlines(File.join(project, path))[n.to_i - 1].to_s.strip
        "  #{l}  #{code[0, 120]}  (failing #{ef[l]}/#{failed.size}, passing #{ep[l]}/#{tests.size - failed.size})"
      end
      "Lines of the project's code the failing tests ran and the passing tests in the same files ran least " \
        "(Coverage, #{tests.size} tests):\n#{lines.join("\n")}"
    end
    
    # Runs ruby on args in the project with lib on the load path and one of the scripts in core/trace loaded; returns
    # what it wrote to the file named by var, parsed, or nil.
    def run_child(project, ruby, env, var, script, args, timeout)
      Dir.mktmpdir("rax-trace-") do |dir|
        out = File.join(dir, "out.json")
        child_env = env.to_h.merge("RUBY_BOX" => nil, "RUBYOPT" => nil, "RAX_TRACE_ROOT" => project, var => out)
        cmd = [ruby, "-W0", *load_paths(project).map { "-I#{_1}" }, "-r#{script}", *args]
        pid = Process.spawn(child_env, *cmd, chdir: project, in: File::NULL, out: File::NULL, err: File::NULL,
                                                 pgroup: true)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        until Process.wait(pid, Process::WNOHANG)
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            Process.kill("KILL", -pid)
            Process.wait(pid)
            return nil
          end
          sleep 0.05
        end
        File.file?(out) ? JSON.parse(File.read(out)) : nil
      end
    rescue SystemCallError, JSON::ParserError
      nil
    end

    # Runs the one test with the tracer; returns its trace, or nil.
    def trace(failing, project, ruby, env)
      run_child(project, ruby, env, "RAX_TRACE_OUT", TRACE, [failing.file, "-n", "/\\A#{Regexp.escape(failing.name)}\\z/"], TIMEOUT_S)
    end

    def report(failing, trace)
      return nil unless trace.is_a?(Hash)

      lines = ["#{failing.klass}##{failing.name} (#{failing.file}):"]
      Array(trace["raises"]).each do |r|
        locals = r["locals"].to_h.map { "#{_1}=#{_2}" }.join(", ")
        lines << "  raised #{r['raised']} at #{r['at']}#{locals.empty? ? '' : "; locals there: #{locals}"}"
      end
      calls = Array(trace["calls"]).last(CALLS)
      lines << "  last calls into the project's code, oldest first:" unless calls.empty?
      calls.each { |c| lines << "    #{c['call']} -> #{c['returned']}  #{c['at']}" }
      Array(trace["unfinished"]).each { |c| lines << "  still running when it ended: #{c['call']}  #{c['at']}" }
      lines.size > 1 ? lines.map { _1.size > LINE ? "#{_1[0, LINE - 3]}..." : _1 }.join("\n") : nil
    end
  end
end
