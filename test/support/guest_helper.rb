# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "rax/guest"
require "rax/client"

# Real guests for tests (design 13): a project with a file, a journal directory, and an outside directory with a
# secret, all in fresh temporary directories that are real paths.
module GuestHelper
  MiB = 1024 * 1024

  def make_dirs
    @root = File.realpath(Dir.mktmpdir("rax-test-"))
    @project = File.join(@root, "project")
    @journal = File.join(@root, "journal")
    @outside = File.join(@root, "outside")
    [@project, @journal, @outside].each { Dir.mkdir(_1, 0o700) }
    File.write(File.join(@project, "a.txt"), "hello\n")
    @secret = File.join(@outside, "secret.txt")
    File.write(@secret, "rax-test-secret\n")
  end

  def remove_dirs
    @guests&.each(&:kill)
    Rax::Client.new(project: @project, home: @home).stop if @home && @project # a host an entry started for the test
    FileUtils.rm_rf(@root) if @root
  end

  def test_limits(**over)
    Rax::Limits.default.with(memory_bytes: 512 * MiB, soft_ms: 10_000, hard_extra_ms: 3000, boot_ms: 20_000, **over)
  end

  def spec(**over)
    Rax::Guest::Spec.new(ruby: Rax::RubyInstall.current, project: @project, journal: @journal, limits: test_limits(**over))
  end

  def start_guest(**over)
    guest = Rax::Guest.start(spec(**over))
    (@guests ||= []) << guest
    guest
  end

  def run_frame(turn, code, soft_ms: 10_000)
    { "t" => "run", "turn" => turn, "code" => code, "soft_ms" => soft_ms, "value_chars" => 2000,
      "snapshot_ms" => 2000, "snapshot_bytes" => 64 * MiB }
  end

  # Runs code in a fresh guest (or the one given) and returns the result frame; the value's text holds what
  # the code returned.
  def run_in_guest(code, guest: nil, turn: 1, soft_ms: 10_000, timeout_ms: 20_000)
    guest ||= start_guest
    guest.request(run_frame(turn, code, soft_ms: soft_ms), timeout_ms: timeout_ms)
  end

  # Ruby that returns "ALLOWED ..." or the errno name of the failure.
  def attempt(body)
    <<~RUBY
      begin
        r = (#{body})
        "ALLOWED \#{r.inspect[0, 100]}"
      rescue SystemCallError => e
        e.class.name.split("::").last
      rescue IOError, NotImplementedError, SecurityError => e
        e.class.name
      rescue StandardError => e
        raise unless e.class.name == "SocketError"

        e.class.name
      end
    RUBY
  end

  def value_of(reply) = reply.dig("value", "text")
end
