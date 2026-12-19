class Grant; def initialize(root) = (@root = root); def read(p) = "ok:#{p}"; end
g = Grant.new("/proj")
b = Ruby::Box.new
b.const_set(:G, g) rescue nil
p b.eval("G.instance_variable_get(:@root)")
b.eval("G.class.class_eval { def read(p) = 'patched' }; G.singleton_class")
p g.read("x"), Grant.new("y").read("z")
f = File.open(__FILE__)
p b.eval("IO.for_fd(#{f.fileno}, autoclose: false).gets")
t = Thread.new { b.eval("begin; sleep; ensure; $n=0; 3.times { begin; sleep 0.2; rescue Exception; end }; end") }
sleep 0.1; t.kill; p t.join(2) ? :killed : :still_alive
p b.eval("Ruby::Box.new.eval('Ruby::Box.current.inspect')")
