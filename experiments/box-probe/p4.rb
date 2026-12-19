tp = TracePoint.new(:call, :c_call){|tp| (Thread.main[:hits] ||= []) << "#{tp.defined_class}##{tp.method_id}" if tp.method_id == :hi || tp.method_id == :upcase }
tp.enable
Thread.main[:hits] = []
$tp_keep = tp
"enabled"
