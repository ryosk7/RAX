out = {}
t = ->(k, &blk){ out[k] = (begin; blk.call; rescue Exception => e; "#{e.class}: #{e.message[0,160]}"; end) }
t.(:fiddle_getpid){ require 'fiddle'; f = Fiddle::Function.new(Fiddle.dlopen(nil)['getpid'], [], Fiddle::TYPE_INT); [f.call, Process.pid] }
t.(:fiddle_setenv){ f = Fiddle::Function.new(Fiddle.dlopen(nil)['setenv'], [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT], Fiddle::TYPE_INT); f.call("FIDDLE_ENV", "yes", 1) }
t.(:fiddle_poke_mem){ s = "AAAA".dup; ptr = Fiddle::Pointer[s]; ptr[0,4] = "ZZZZ"; s }
t.(:require_so_json_ext){ require 'json'; JSON.generate([1]) }
t.(:require_so_ripper){ require 'ripper'; Ripper.sexp("1").first }
t.(:iseq_compile_eval){ RubyVM::InstructionSequence.compile("[self.inspect, Ruby::Box.current.inspect]").eval }
t.(:iseq_to_binary){ $bin = RubyVM::InstructionSequence.compile("40+2").to_binary; $bin.bytesize }
t.(:iseq_load_from_binary){ RubyVM::InstructionSequence.load_from_binary($bin).eval }
t.(:iseq_load_from_binary_corrupt){ b = $bin.dup; b.setbyte(b.bytesize/2, (b.getbyte(b.bytesize/2)^0xff)); RubyVM::InstructionSequence.load_from_binary(b).eval }
class BoxOnly; def initialize; @v = 1; end; end
t.(:marshal_box_class_rt){ Marshal.load(Marshal.dump(BoxOnly.new)).inspect }
$dump = Marshal.dump(BoxOnly.new)
Thread.main[:dump] = $dump
out.each{|k,v| $stderr.puts "  #{k}: #{v}"}
nil
