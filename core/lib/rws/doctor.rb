# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "rws/guest"
require "rws/store"

module RWS
  # `rws doctor` (design 10.1): checks what the guest needs, runs one contained test turn in a temporary
  # project, and prints what to fix. Returns the exit status: 0 when everything works.
  module Doctor
    PIN = "4.1.0"

    module_function

    # hint is said after a failed containment check: where to get a Ruby with the restricted box.
    def run(out: $stdout, env: ENV, check_box: -> { Guest.check! }, hint: nil)
      ok = true
      check = lambda do |name, passed, detail|
        ok &&= passed
        out.puts("#{passed ? 'ok  ' : 'FAIL'} #{name}: #{detail}")
      end
      check.call("ruby", RUBY_VERSION == PIN, "#{RUBY_VERSION} at #{RbConfig.ruby}#{RUBY_VERSION == PIN ? '' : " (rws needs #{PIN})"}")
      home = Store.home(env)
      check.call("store", writable?(home), home)
      begin
        check_box.call
        check.call("containment", true, "#{RUBY_PLATFORM}: restricted Ruby::Box")
      rescue ContainmentUnavailable => e
        check.call("containment", false, e.message)
        out.puts(hint) if hint
        return 1
      end
      test_turn(check)
      ok ? 0 : 1
    end

    def writable?(home)
      FileUtils.mkdir_p(home, mode: 0o700)
      File.writable?(home)
    rescue SystemCallError
      false
    end

    # One turn in a box on a temporary project: it reads and writes the project, and cannot write outside it.
    def test_turn(check)
      root = File.realpath(Dir.mktmpdir("rws-doctor-"))
      project = File.join(root, "project")
      journal = File.join(root, "journal")
      [project, journal].each { Dir.mkdir(_1, 0o700) }
      File.write(File.join(project, "probe.txt"), "ok")
      spec = Guest::Spec.new(ruby: RubyInstall.current, project: project, journal: journal, limits: Limits.default)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      guest = Guest.start(spec)
      boot_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
      code = "w = begin; File.write('../outside', 'y'); 'written'; rescue SystemCallError => e; e.class.name; end\n" \
             "File.write('x', 'y')\n[RUBY_VERSION, File.read('probe.txt'), w]"
      reply = guest.request({ "t" => "run", "turn" => 1, "code" => code, "soft_ms" => 10_000, "value_chars" => 200,
                              "snapshot_ms" => 2000, "snapshot_bytes" => 1 << 20 }, timeout_ms: 20_000)
      text = reply.dig("value", "text").to_s
      passed = reply["status"] == "ok" && text.start_with?("[\"#{PIN}\", \"ok\", \"Errno::") &&
               !File.exist?(File.join(root, "outside")) && File.exist?(File.join(project, "x"))
      check.call("contained test turn", passed, "#{text} (started in #{boot_ms} ms)")
    rescue ContainmentUnavailable, Guest::Killed => e
      check.call("contained test turn", false, e.message)
    ensure
      guest&.kill
      FileUtils.rm_rf(root) if root
    end
  end
end
