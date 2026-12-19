# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "rax/guest"
require "rax/iseq_cache"
require "rax/store"

module Rax
  # `rax doctor` (design 10.5): checks what the guest needs, runs one contained test turn in a temporary
  # project, and prints what to fix. Returns the exit status: 0 when everything works.
  module Doctor
    PIN = "4.0.10"

    module_function

    def run(out: $stdout, env: ENV, launcher: nil)
      ok = true
      check = lambda do |name, passed, detail|
        ok &&= passed
        out.puts("#{passed ? 'ok  ' : 'FAIL'} #{name}: #{detail}")
      end
      check.call("ruby", RUBY_VERSION == PIN, "#{RUBY_VERSION} at #{RbConfig.ruby}#{RUBY_VERSION == PIN ? '' : " (RAX needs #{PIN})"}")
      home = Store.home(env)
      check.call("store", writable?(home), home)
      begin
        launcher ||= Guest.launcher
        launcher.check!
        check.call("containment", true, "#{RUBY_PLATFORM}: requirements found")
      rescue ContainmentUnavailable => e
        check.call("containment", false, e.message)
        return 1
      end
      test_turn(check, launcher, env)
      ok ? 0 : 1
    end

    def writable?(home)
      FileUtils.mkdir_p(home, mode: 0o700)
      File.writable?(home)
    rescue SystemCallError
      false
    end

    def test_turn(check, launcher, env)
      root = File.realpath(Dir.mktmpdir("rax-doctor-"))
      project = File.join(root, "project")
      scratch = File.join(root, "scratch")
      [project, scratch].each { Dir.mkdir(_1, 0o700) }
      File.write(File.join(project, "probe.txt"), "ok")
      spec = Guest::Spec.new(ruby: RubyInstall.current, project: project, scratch: scratch, limits: Limits.default)
      iseq = ISeqCache.ensure(Store.home(env), spec.ruby, boot_libs: Guest::BOOT_LIBS,
                                               guest_path: ->(path) { launcher.guest_path(spec, path) })
      check.call("ISeq cache", !iseq.nil?, iseq || "could not be built; the guest compiles at boot")
      spec = spec.with(iseq: iseq) if iseq
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      guest = Guest.start(spec, launcher: launcher)
      boot_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
      code = "w = begin; File.write('x', 'y'); 'written'; rescue SystemCallError => e; e.class.name; end\n" \
             "[RUBY_VERSION, File.read('probe.txt'), w]"
      reply = guest.request({ "t" => "run", "turn" => 1, "code" => code, "soft_ms" => 10_000, "value_chars" => 200,
                              "snapshot_ms" => 2000, "snapshot_bytes" => 1 << 20 }, timeout_ms: 20_000)
      text = reply.dig("value", "text").to_s
      passed = reply["status"] == "ok" && text.start_with?("[\"#{PIN}\", \"ok\", \"Errno::")
      check.call("contained test turn", passed, "#{text} (started in #{boot_ms} ms)")
    rescue ContainmentUnavailable, Guest::Killed => e
      check.call("contained test turn", false, e.message)
    ensure
      guest&.kill
      FileUtils.rm_rf(root) if root
    end
  end
end
