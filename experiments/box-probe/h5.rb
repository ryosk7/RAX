require 'timeout'
def rss = File.read("/proc/self/status")[/VmRSS:\s+(\d+)/,1].to_i
b = Ruby::Box.new
t0 = Time.now
r = begin; Timeout.timeout(1) { b.eval("loop {}") }; rescue Timeout::Error => e; "Timeout::Error after #{(Time.now-t0).round(2)}s"; end
p ruby_busy_loop: r
t0 = Time.now
r = begin; Timeout.timeout(1) { b.eval("x=0; while true; x+=1; end") }; rescue Timeout::Error; "Timeout::Error after #{(Time.now-t0).round(2)}s"; end
p while_loop: r
# C-level blocking: a long single C call
t0 = Time.now
r = begin; Timeout.timeout(1) { b.eval("('a'*50_000_000).gsub('a','b').size; ('x'*200_000_000).reverse.size; 'done'") }; rescue Timeout::Error; "Timeout::Error after #{(Time.now-t0).round(2)}s"; end
p c_heavy: r
# box that rescues Exception to swallow interrupts
t0 = Time.now
r = begin; Timeout.timeout(1) { b.eval("begin; loop {}; rescue Exception; retry; end") }; rescue Timeout::Error; "Timeout::Error after #{(Time.now-t0).round(2)}s"; end
p swallow: r
