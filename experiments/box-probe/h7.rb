require 'timeout'
def rss = File.read("/proc/self/status")[/VmRSS:\s+(\d+)/,1].to_i/1024
b = Ruby::Box.new
r0 = rss
b.eval("$keep = Array.new(300) { 'x' * 1_000_000 }; nil")
p rss_mb_before: r0, rss_mb_after_box_alloc: rss
p box_api_for_memory: Ruby::Box.instance_methods(false).grep(/mem|size|stat/), gc_stat_keys_box: GC.stat.keys.grep(/box/)
t0 = Time.now
r = begin; Timeout.timeout(1) { b.eval("a=[]; loop { a << ('y'*100_000) }") }; rescue Timeout::Error; "Timeout::Error"; rescue NoMemoryError => e; "NoMemoryError"; end
p alloc_loop: r, secs: (Time.now-t0).round(2), rss_mb: rss
b = nil; GC.start; GC.start
p rss_after_drop_box_and_gc: rss
