$VERBOSE=nil
SECRET="root-secret"
b = Ruby::Box.new
p hide: (b.eval("Ruby.send(:remove_const, :Box); defined?(Ruby::Box).inspect") rescue "#{$!.class}: #{$!.message}")
p main_still_has_box: defined?(Ruby::Box).inspect
p recover_via_objectspace: (b.eval("k = ObjectSpace.each_object(Class).find { |c| c.name == 'Ruby::Box' }; k && k.main.eval('SECRET')") rescue "#{$!.class}: #{$!.message}")
p recover_via_singleton: (b.eval("ObjectSpace.each_object(Module).select{|m| m.inspect.include?('Ruby::Box')}.first(3).map(&:inspect)") rescue "#{$!.class}")
