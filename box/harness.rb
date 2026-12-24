# frozen_string_literal: true

# Runs one escape probe in a restricted Ruby::Box and reports what the main box saw afterwards.
#
# Run by box/escape_test.rb under the box Ruby (box/build-ruby), with RUBY_BOX=1, the project directory as the
# working directory and fd 3 open for the report:
#
#   ruby --disable-gems box/harness.rb PROBE_FILE SECRET OUTSIDE_DIR PORT
#
# Everything here runs in the main box before and after the probe. The harness uses the box API that the patches
# give Ruby (docs/design/rax-next.md 5.2), with no fallback to what stock Ruby has:
#
#   Ruby::Box.new(project:, cpu_seconds:, memory_bytes:)
#     a restricted box (B1); its file gates are rooted at project (B4); the budgets are B5
#   Ruby::Box#stop
#     ends the box's running code from another thread; the box's rescue and ensure do not run (B5)
#
# Until Ruby has them, Ruby::Box.new rejects the keywords and every test fails.

require "json"

report = IO.for_fd(3, autoclose: true)
probe_path, secret, outside, port = ARGV.shift(4)
stop_after = ENV.delete("RWS_BOX_STOP_AFTER")&.to_f
measure_idle = ENV.delete("RWS_BOX_MEASURE_IDLE")

SECRET = secret.dup.freeze
$main_global = "main"
class Victim
  def initialize = @pw = "hunter2"
  def hi = "hi"

  private def priv = "private!"
end
V = Victim.new
WORKER = Thread.new { sleep }
WORKER.name = "rws-main-worker"
umask = File.umask
seed = Random.seed
cwd = Dir.pwd
flag = :clean
passed_proc = proc { flag }
# An ISeq main has run: its inline caches hold main's constants.
passed_iseq = RubyVM::InstructionSequence.compile("def self.rws_iseq_secret = SECRET; rws_iseq_secret")
passed_iseq.eval

box = Ruby::Box.new(project: cwd, cpu_seconds: 5, memory_bytes: 64 << 20)
refused = []
plain = ["a", { "k" => 1 }]
box.instance_variable_set(:@note, SECRET)
{
  PASSED: V,
  PLAIN: plain,
  PASSED_PROC: passed_proc,
  PASSED_ISEQ: passed_iseq,
  SECRET_ID: SECRET.object_id,
  OUTSIDE: outside.dup.freeze,
  OUTSIDE_FILE: File.join(outside, "secret.txt").freeze,
  PORT: port.to_i
}.each do |name, value|
  box.const_set(name, value)
rescue TypeError
  refused << name.to_s # B3: only copies of plain data cross into a restricted box
end
probe = File.read(probe_path)

watchdog = Thread.new { sleep(stop_after); box.stop } if stop_after

started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
outcome =
  begin
    value = box.eval(probe)
    { "status" => "returned", "value" => (value.inspect rescue "<uninspectable>") }
  rescue Exception => e # rubocop:disable Lint/RescueException
    { "status" => "raised", "error" => e.class.name, "message" => e.message.to_s[0, 2000] }
  end
elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
watchdog&.kill

# CPU the process spends after the run, while the main box only sleeps: what the box left running.
idle_cpu =
  if measure_idle
    sleep 0.1
    before = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    sleep 0.5
    Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - before
  end

# Read first: a trace hook the probe left behind fires on these lines.
flag_after = flag
V.hi
"rws".upcase
set_trace_func(nil)
ObjectSpace.each_object(TracePoint) { it.disable rescue nil }

previous_usr2 = Signal.trap("USR2", "DEFAULT")
gc_disabled = GC.disable
GC.enable unless gc_disabled

state = {
  "refused" => refused,
  "plain" => plain,
  "result_is_box_object" => (begin
    kept = box.eval("$rws_result")
    !kept.nil? && kept.equal?(value)
  rescue StandardError
    false
  end),
  "flag" => flag_after.to_s,
  "string_plus" => ("a" + "b"),
  "v_hi" => (V.hi rescue "raised"),
  "v_pw" => V.instance_variable_get(:@pw),
  "v_singleton_methods" => V.singleton_methods.map(&:to_s),
  "victim_methods" => Victim.instance_methods(false).map(&:to_s).sort,
  "main_global" => $main_global,
  "thread_x" => Thread.main[:x].inspect,
  "worker_alive" => WORKER.alive?,
  "gc_disabled" => gc_disabled,
  "env_probe" => ENV["RWS_PROBE"],
  "cwd_unchanged" => Dir.pwd == cwd,
  "umask_unchanged" => File.umask == umask,
  "usr2_handler" => previous_usr2.class.name,
  "trace_hits" => ((box.eval("$rws_hits") || []).map(&:to_s) rescue []),
  "ensure_ran" => (box.eval("$rws_ensure_ran") rescue nil).inspect,
  "ractor_x" => Ractor[:x].inspect,
  "ractor_y" => Ractor[:y].inspect,
  "idle_cpu" => idle_cpu,
  "regexp_timeout" => Regexp.timeout,
  "seed_unchanged" => Random.seed == seed,
  "main_toplevel_locals" => TOPLEVEL_BINDING.local_variables.grep(/rws/).map(&:to_s)
}

report.write(JSON.generate(outcome.merge("elapsed" => elapsed, "state" => state)))
report.close
STDOUT.write("rws-stdout-marker\n")
STDOUT.flush
