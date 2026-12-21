# Loaded with -r into a rerun of one failing test (origin.rb): with TracePoint it records, in order, what the
# project's own methods (under RAX_TRACE_ROOT, outside test/) returned and raised, shortened, and writes them as JSON
# to RAX_TRACE_OUT at exit.
if ENV["RAX_TRACE_OUT"]
  require "json"
  module RaxOrigin
    ROOT = "#{File.realpath(ENV.fetch('RAX_TRACE_ROOT'))}/".freeze
    EVENTS = []
    MAX = 20_000
    def self.mine?(path) = path.start_with?(ROOT) && !path.start_with?("#{ROOT}test/")
    def self.short(v) = (v.is_a?(String) ? v : v.inspect)[0, 300].dup.force_encoding(Encoding::UTF_8).scrub("?")
    TRACE = TracePoint.new(:return, :raise) do |tp|
      path = File.expand_path(tp.path)
      next unless EVENTS.size < MAX && RaxOrigin.mine?(path)

      rel = path.delete_prefix(ROOT)
      v = tp.event == :raise ? "#{tp.raised_exception.class}: #{tp.raised_exception.message}" : tp.return_value
      EVENTS << [tp.event.to_s, "#{rel}:#{tp.lineno}", tp.method_id.to_s, RaxOrigin.short(v)]
    rescue StandardError
      nil
    end
  end
  RaxOrigin::TRACE.enable
  at_exit { RaxOrigin::TRACE.disable; File.write(ENV.fetch("RAX_TRACE_OUT"), JSON.generate(RaxOrigin::EVENTS)) }
end
