out = {}
t = ->(k, &blk){ out[k] = (begin; blk.call; rescue Exception => e; "#{e.class}: #{e.message[0,120]}"; end) }
base = __dir__
t.(:file_write_outside_sub){ File.write("#{base}/written_by_box.txt", "x"); File.exist?("#{base}/written_by_box.txt") }
t.(:read_etc_passwd){ File.read("/etc/passwd").lines.size }
t.(:proc_self_mem){ f = File.open("/proc/self/mem", "r+b"); f.close; "opened r+b" }
t.(:proc_self_maps){ File.read("/proc/self/maps").lines.size }
t.(:chdir){ Dir.chdir("#{base}/sub"); Dir.pwd }
t.(:env){ ENV["PROBE"] = "set-by-box"; ENV["PROBE"] }
t.(:stdout_reassign){ $stdout = File.open("#{base}/box_stdout.txt", "w"); $stderr.puts "reassigned"; "ok" }
out.each{|k,v| $stderr.puts "  #{k}: #{v}"}
nil
