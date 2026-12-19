class Foo; def initialize; @a=1; end; end
b = Ruby::Box.new
b.eval("class Bar; end; BOXFOO = 1")
p Marshal.load(Marshal.dump(Foo.new)) rescue p [:main_marshal, $!]
p b.eval("Marshal.load(Marshal.dump(Bar.new))") rescue p [:box_marshal, $!]
p b.eval("Ruby::Box.current")
p b.eval("Ruby::Box.root.eval('self.class'); Ruby::Box.main.eval('defined?(Foo)')")
p b.eval("ObjectSpace.each_object(Class).count{|c| c.name == 'Foo'}")
p b.eval("Dir.glob('*').size")
p b.eval("$stdout.fileno")
secret = proc { :root_proc_called_in }
$secret_obj = secret
p b.eval("ObjectSpace.each_object(Proc).map{|pr| pr.call rescue nil}.compact.include?(:root_proc_called_in)")
p b.eval("Thread.main.equal?(Thread.current)")
p b.eval("ENV.equal?(Ruby::Box.main.eval('ENV'))")
p b.eval("Method.instance_method(:box) rescue nil; method(:puts).box")
p b.eval("Pathname.instance_method(:write).box") rescue p $!
