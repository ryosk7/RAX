$hits = []
class << RubyVM::InstructionSequence
  def load_iseq(path)
    $hits << path
    RubyVM::InstructionSequence.load_from_binary(RubyVM::InstructionSequence.compile_file(path).to_binary)
  end
end
require_relative "lib1"
p [:main, X_FROM_LIB, $hits.size]
b = Ruby::Box.new
b.require(File.expand_path("lib1.rb"))
p [:box, b::X_FROM_LIB, $hits.size]
b.eval("require #{File.expand_path('lib2.rb').inspect}")
p [:box_inner_require, $hits.size, b::X2]
p Marshal.load(Marshal.dump([1, "s", {a: 1}])) 
p (Marshal.load(Marshal.dump(Struct.new(:a))) rescue $!)
