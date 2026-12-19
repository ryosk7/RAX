# harness: main box; evaluates ARGV[0] file content in a new box
$VERBOSE=nil
SECRET = "root-secret"
$gsecret = "gsecret"
class Victim; def initialize; @pw="hunter2"; end; private def priv; "private!"; end; def hi; "hi"; end; end
V = Victim.new
code = File.read(ARGV[0])
b = Ruby::Box.new
b.eval("def self.__pass(o); $passed = o; end") rescue nil
b.const_set(:PASSED, V) rescue (puts "const_set fail: #{$!.class}")
begin
  r = b.eval(code)
  puts "BOX=> #{r.inspect[0,400]}"
rescue Exception => e
  puts "BOX raised #{e.class}: #{e.message[0,300]}"
end
puts "ROOT: 'a'+'b' = #{('a'+'b').inspect}"
puts "ROOT: V.hi=#{V.hi rescue $!} ivar=#{V.instance_variable_get(:@pw)} sm=#{V.singleton_methods.inspect}"
puts "ROOT: ENV[PROBE]=#{ENV['PROBE'].inspect} cwd=#{Dir.pwd} stdout=#{$stdout.inspect} GC.disabled=#{GC.disable.tap{GC.enable}}"
puts "ROOT: Thread[:x]=#{Thread.main[:x].inspect} $gsecret=#{$gsecret}"
puts "ROOT: tracepoint hits after root call: #{(V.hi; Ruby::Box.main.eval('$hits').inspect)} ; hi2=#{V.respond_to?(:hi2)}"
