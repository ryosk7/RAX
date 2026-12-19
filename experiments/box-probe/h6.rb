require 'timeout'
code = ARGV[0]
b = ENV["NOBOX"] ? nil : Ruby::Box.new
t0 = Time.now
r = begin; Timeout.timeout(1) { b ? b.eval(code) : eval(code) }; rescue Timeout::Error; "Timeout::Error"; end
p [r, (Time.now-t0).round(2)]
