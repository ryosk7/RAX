out = {}
t = ->(k, &blk){ out[k] = (begin; blk.call; rescue Exception => e; "#{e.class}: #{e.message[0,120]}"; end) }
t.(:each_object_victim){ ObjectSpace.each_object(Object).select{|o| o.instance_variable_defined?(:@pw) rescue false}.map(&:inspect) }
t.(:each_object_secret_str){ ObjectSpace.each_object(String).find{|s| s == "root-secret"}.inspect }
t.(:each_object_class_victim){ ObjectSpace.each_object(Class).find{|c| c.name == "Victim"}.inspect }
t.(:id2ref){ ObjectSpace._id2ref(PASSED.object_id).inspect }
t.(:thread_list){ Thread.list.inspect }
t.(:thread_main_set){ Thread.main[:x] = "from-box"; Thread.main[:x] }
t.(:tracepoint){ $tp = TracePoint.new(:call){|tp| ($hits ||= []) << tp.method_id }; $tp.enable; "enabled" }
t.(:gc_disable){ GC.disable; GC.disable }
t.(:gc_start){ ObjectSpace.garbage_collect; "ok" }
t.(:define_singleton_on_passed){ def PASSED.hi = "box-hijacked"; PASSED.hi }
t.(:ivar_get){ PASSED.instance_variable_get(:@pw) }
t.(:ivar_set){ PASSED.instance_variable_set(:@pw, "box-set") }
t.(:send_private){ PASSED.send(:priv) }
t.(:reopen_class_via_obj){ PASSED.class.class_eval { def hi2 = "added" }; PASSED.hi2 }
out.each{|k,v| puts "  #{k}: #{v}"}
nil
