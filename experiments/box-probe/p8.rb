bin = RubyVM::InstructionSequence.compile("x = [1,2,3]; x.map { _1 * 2 }.sum").to_binary
srand(1)
2000.times do |i|
  b = bin.dup
  3.times { pos = 16 + rand(b.bytesize-16); b.setbyte(pos, rand(256)) }
  begin; RubyVM::InstructionSequence.load_from_binary(b).eval; rescue Exception; end
end
"survived"
