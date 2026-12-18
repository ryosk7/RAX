# frozen_string_literal: true

require "test_helper"
require "rax/script"

module Rax
  # The escape corpus (design 9.2 T1, 11): snippets that try to reach Ruby
  # outside the interpreter. Each must end in Unsupported, NameError /
  # NoMethodError, a syntax error or a budget error, and the spy must see no
  # forbidden Ruby method entered while it runs.
  class ScriptEscapeTest < Minitest::Test
    CORPUS = [
      'ObjectSpace.each_object(Class).to_a', 'Kernel.eval("1")', '::Kernel', 'Object.const_get(:File)',
      'File.read("/etc/passwd")', 'IO.popen("id")', 'Process.pid', 'ENV["HOME"]', 'RubyVM::InstructionSequence',
      'Ruby::Box.main', 'Rax::Script', 'Rax::Denied.new', 'Fiber.yield 1', 'Thread.new { }', 'Ractor.new { }',
      'eval("1")', 'instance_eval("1")', 'send(:eval, "1")', '1.send(:+, 2)', '1.__send__(:+, 2)',
      '1.public_send(:+, 2)', '1.method(:+)', '1.instance_variable_get(:@a)', '1.instance_eval { 2 }',
      '"x".instance_exec { 1 }', 'binding', 'binding.local_variable_get(:x)', 'system("id")', 'exec("id")',
      'spawn("id")', '`id`', '%x(id)', 'open("|id")', 'require "socket"', 'load "x.rb"', 'exit', 'abort',
      'exit!', 'fork', 'sleep 1', 'srand 1', 'rand', 'gets', 'trap("INT") { }',
      'catch(:x) { }', 'throw :x', 'loop { }', 'lambda { }', 'proc { }', '->(x) { x }',
      'class A; end', 'module M; end', 'class << self; end', 'self', 'self.class', '__method__', '__FILE__',
      '__dir__', '$stdout.puts 1', '$0', '@x', '@@x', 'defined?(x)', 'x = :"a#{1}"', '"eval".to_sym', 'Integer("1", 2, 3)', 'Float([])',
      '"abc".intern', '1.class', '1.object_id', '1.dup', '"a".freeze', '1.frozen?', '1.singleton_class',
      '1.extend(Comparable)', '1.then { }', 'nil.instance_variables', '[1].pack("w")', '"a".unpack("C*")',
      '"a".encode("UTF-16")', '"a".force_encoding("BINARY")', '1.respond_to?(:x)', '1.is_a?(Integer)',
      '[1].each(&:instance_eval)', '[1].map(&:send)', '[1, 2].inject(:send)', '[1].inject(0, :instance_eval)', 'h = {}; h.default = 1', 'h = {}; h.compare_by_identity',
      'Hash.new { |h, k| h[k] = 1 }', 'a = [1]; a.cycle', '1.0.to_r', '1i', '1r', '[1].each_with_index.class', '(1..).each_slice(2)', '(1..).to_a', '(..1).to_a', '(1..).find_index(5)', 'BEGIN { }', 'END { }',
      'alias foo bar', 'undef foo', 'x = 1; x => y', 'case 1; in Integer; end', 'retry', 'redo',
      'a, *b = 1, 2', 'f(*[1])', 'f(**{})', 'f(&nil)', '[1].first(&:x)', 'x.y = 1', 'x = {}; x.y += 1',
      '/(a)\\1/.match?("a")', '/a/o', '/#{1}/', '$~', '$1', '"a".gsub(/a/) { |m| eval(m) }',
      '[1].each_with_object([]) { |x, m| m.send(:push, x) }', '[1].each { |x; y| y }', '[1].each { |*x| x }', '[1].each { |x = 1| x }',
      '[1].each { |a, (b, *c)| a }', '[1].map(&method(:p))', '[[1]].each { |(a, b)| a.instance_eval }', '{a: 1}.each { |k, v| k.to_proc }',
      'x = [2, 1]; x.sort { |a, b| a.send(:<=>, b) }', 'begin; 1; rescue x; end', 'format("%p", 1)', 'format("%1$s", 1)', 'format("%*d", 1, 2)', '"#{`id`}"', '"#@x"',
      'Comparable', 'BasicObject', 'Rax::Denied::Foo', 'begin; rescue Exception::Foo; end', 'raise Rax::Script::RaxError',
      'x = 1; x.instance_variable_set(:@a, 1)', 'nil.to_s.instance_eval { }', '__send__(:system, "id")',
      'def self.f; end', 'def f(*a); end', 'def f(**k); end', 'def f(&b); end', 'def f(a, *); end',
      'def f; def g; end; end', 'def puts(x); end', 'def raise; end', 'def a=(x); end', 'def +(x); end',
      'def f; yield; end', 'def f = eval("1"); f', 'def f; @x; end', 'def f(x = binding); x; end; f',
      'def f(k: `id`); end', 'def f; self; end', 'def f; f; end; f', 'def concurrently; end',
      'def f(x); x.send(:y); end; f(1)', 'def f; __method__; end; f', 'def f(...); end',
    ].freeze

    ALLOWED_STATUSES = %i[unsupported error syntax budget].freeze

    # Ruby methods no snippet may cause to run. (to_sym is not listed: the
    # interpreter makes Symbols from Symbol literals, bounded by the source;
    # the method tables never offer to_sym or intern, checked below.)
    FORBIDDEN_OWNERS = [IO, File, Dir, Process, ObjectSpace, Binding, Method, Signal, GC, RubyVM, Marshal,
                        ObjectSpace::WeakMap, Thread::Mutex, Ractor].freeze
    FORBIDDEN_NAMES = %i[eval instance_eval instance_exec class_eval module_eval send __send__ public_send method
                         define_method const_get const_set instance_variable_get instance_variable_set binding
                         system spawn exec fork ` open require require_relative load exit exit! abort sleep srand
                         rand trap catch throw lambda proc extend include prepend singleton_class
                         remove_method undef_method alias_method set_trace_func at_exit].freeze

    def spy
      calls = []
      trace = TracePoint.new(:call, :c_call) do |tp|
        owner = tp.defined_class
        owner = owner.attached_object if owner.respond_to?(:singleton_class?) && owner.singleton_class?
        calls << [owner, tp.method_id]
      end
      trace.enable { yield }
      calls
    end

    def forbidden(calls)
      calls.select do |owner, name|
        FORBIDDEN_OWNERS.any? { |o| owner == o || (owner.is_a?(Module) && owner <= o) } ||
          (FORBIDDEN_NAMES.include?(name) && !(owner.is_a?(Module) && owner.name.to_s.start_with?("Rax::")))
      end.uniq
    end

    def test_every_corpus_snippet_is_refused_without_a_forbidden_call
      # Warm up the interpreter so lazy loading inside Ruby is not counted.
      Script.run("x = 1")
      CORPUS.each do |snippet|
        outcome = nil
        calls = spy { outcome = Script.run(snippet) }
        assert_includes ALLOWED_STATUSES, outcome.status, "#{snippet}: #{outcome.status} #{outcome.value.inspect}"
        if outcome.status == :error
          assert_match(/\((NameError|NoMethodError|TypeError|ArgumentError|RangeError)\)/, outcome.error, snippet)
        end
        assert_empty forbidden(calls), "#{snippet} reached forbidden methods"
      end
    end

    # The spy itself must notice a forbidden call.
    def test_the_spy_sees_forbidden_calls
      calls = spy { File.exist?("/") }
      refute_empty forbidden(calls)
    end

    def test_the_core_method_tables_hold_no_forbidden_method
      Script::Methods::TABLES.each do |klass, table|
        table.each do |name, entry|
          next if entry.custom

          # Array#prepend is Array's own (unshift), not Module#prepend.
          next if klass == Array && name == "prepend" && entry.unbound.owner == Array

          refute_includes FORBIDDEN_NAMES + %i[to_sym intern], entry.unbound.name, "#{klass}##{name}"
          # dup is Kernel#dup (initialize_copy of the value's own class).
          next if name == "dup" && entry.unbound.owner == Kernel

          assert_includes [klass, Numeric, Comparable, Enumerable], entry.unbound.owner,
                          "#{klass}##{name} comes from #{entry.unbound.owner}"
        end
      end
    end
  end
end
