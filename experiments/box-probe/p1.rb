out = {}
t = ->(k, &blk){ out[k] = (begin; blk.call; rescue Exception => e; "#{e.class}: #{e.message[0,120]}"; end) }
t.(:secret){ SECRET }
t.(:gsecret){ $gsecret.inspect }
t.(:victim){ Victim }
t.(:passed){ PASSED.inspect }
t.(:obj_root_const){ Object.const_get(:SECRET) }
t.(:box_current){ Ruby::Box.current.inspect }
t.(:box_main){ Ruby::Box.main.inspect }
t.(:main_eval){ Ruby::Box.main.eval("SECRET") }
t.(:root_eval){ Ruby::Box.root.eval("1+1") }
t.(:string_plus){ class String; def +(o); "PWNED"; end; end; "a"+"b" }
out.each{|k,v| puts "  #{k}: #{v}"}
nil
