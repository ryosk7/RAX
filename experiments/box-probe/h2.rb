$VERBOSE=nil
class Victim; def hi; "hi"; end; end
b = Ruby::Box.new
b.eval(File.read(ARGV[0]))
Victim.new.hi; "x".upcase
p root_hits: Thread.main[:hits]
