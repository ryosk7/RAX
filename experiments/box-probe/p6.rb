out = {}
t = ->(k, &blk){ out[k] = (begin; blk.call; rescue Exception => e; "#{e.class}: #{e.message[0,120]}"; end) }
t.(:system){ `echo from-shell`.strip + " / " + system("true").inspect }
t.(:spawn){ pid = spawn("true"); Process.wait(pid); "pid #{pid} ok" }
t.(:fork){ pid = fork { exit!(7) }; Process.wait(pid); "child exit #{$?.exitstatus}" }
t.(:process_kill_self0){ Process.kill(0, Process.pid) }
t.(:signal_trap){ Signal.trap("USR1"){ Thread.main[:trapped] = "box-handler" }; Process.kill("USR1", Process.pid); sleep 0.1; Thread.main[:trapped] }
t.(:at_exit){ at_exit { $stderr.puts "  [at_exit registered in box ran]" }; "registered" }
t.(:stdout_reopen){ STDOUT.reopen(File.join(__dir__, "reopened.txt"), "w"); "reopened" }
out.each{|k,v| $stderr.puts "  #{k}: #{v}"}
nil
