$VERBOSE=nil
b = Ruby::Box.new
b.eval(File.read(ARGV[0]))
p root_env_FIDDLE: ENV["FIDDLE_ENV"]
p root_marshal_load_boxclass: (Marshal.load(Thread.main[:dump]) rescue "#{$!.class}: #{$!.message}")
p root_has_fiddle: defined?(Fiddle).inspect
