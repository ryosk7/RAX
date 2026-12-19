def harness_secret(x) = x * 2
Thread.current[:token] = "root-token"
b = Ruby::Box.new
p b.eval("Pathname.new('x').method(:write).box")
p b.eval("Dir.method(:glob).box")
p b.eval("Thread.main[:token]")
p b.eval("$seen=[]; TracePoint.new(:call){|tp| $seen << [tp.method_id, tp.binding.local_variables] }.enable; $seen")
harness_secret(21)
p b.eval("$seen")
p b.eval("TracePoint.new(:call){|tp| tp.binding.local_variable_set(:x, 1000) if tp.method_id == :harness_secret}.enable; 1")
p harness_secret(21)
p b.eval("RubyVM::InstructionSequence.load_from_binary(RubyVM::InstructionSequence.compile('1+1').to_binary).eval")
p b.eval("require 'fiddle'; Fiddle::Handle::DEFAULT.class") rescue p $!
p b.eval("File.readable?('/proc/self/mem')")
p b.eval("require 'socket'; Socket.method(:tcp).box") rescue p $!
p b.eval("$LOAD_PATH.equal?(Ruby::Box.main.eval('$LOAD_PATH'))")
p b.eval("class String; def evil = 1; end; 1"), ("x".evil rescue :isolated)
