# frozen_string_literal: true

require "json"

module Rax
  # Loaded with `ruby -r` into a rerun of one failing test (`rax hook post-tool`, docs/design/ruby-behind.md), never
  # into RAX itself. With TracePoint it keeps, for the project's own code (under RAX_TRACE_ROOT, outside test/ and
  # vendored gems), the last calls with their arguments and return values, and where exceptions were raised with the
  # locals there, leaving out those the project's code rescued itself (TracePoint's :rescue); at exit it writes them
  # as JSON to RAX_TRACE_OUT.
  module Trace
    LAST = 12
    RAISES = 3
    SHOW = 100

    module_function

    def short(value)
      text = value.inspect
      text.size > SHOW ? "#{text[0, SHOW - 3]}..." : text
    rescue StandardError, NotImplementedError
      "#<#{value.class}>"
    end

    def own?(path, root)
      path&.start_with?(root) && !path.start_with?("#{root}test/", "#{root}vendor/", "#{root}spec/")
    end

    def where(tp, root) = "#{tp.path.delete_prefix(root)}:#{tp.lineno}"

    def label(tp)
      owner = tp.defined_class
      owner = owner.attached_object if owner.respond_to?(:singleton_class?) && owner.singleton_class?
      sep = tp.defined_class&.singleton_class? ? "." : "#"
      "#{owner.respond_to?(:name) ? owner.name : owner}#{sep}#{tp.method_id}"
    rescue StandardError
      tp.method_id.to_s
    end

    def args(tp)
      tp.parameters.filter_map do |_, name|
        next unless name && !name.to_s.start_with?("*", "&")

        "#{name}=#{short(tp.binding.local_variable_get(name))}"
      rescue NameError
        nil
      end
    end

    def start(root:, out:)
      root = "#{File.realpath(root)}/"
      calls = []
      stack = []
      raises = []
      @trace = TracePoint.new(:call, :return, :raise, :rescue) do |tp|
        next unless own?(tp.path, root)

        case tp.event
        when :call
          stack << { "call" => "#{label(tp)}(#{args(tp).join(', ')})", "at" => where(tp, root) }
        when :return
          entry = stack.pop or next
          entry["returned"] = short(tp.return_value)
          calls << entry
          calls.shift while calls.size > LAST
        when :raise
          locals = tp.binding.local_variables.first(8).to_h { [_1.to_s, short(tp.binding.local_variable_get(_1))] }
          raises << { "id" => tp.raised_exception.object_id, "at" => where(tp, root), "locals" => locals,
                      "raised" => "#{tp.raised_exception.class}: #{tp.raised_exception.message.to_s[0, 200]}" }
        when :rescue
          raises.reject! { _1["id"] == tp.raised_exception.object_id }
        end
      end
      @trace.enable
      at_exit do
        @trace.disable
        raises = raises.last(RAISES).map { _1.except("id") }
        File.write(out, JSON.generate({ "calls" => calls, "raises" => raises, "unfinished" => stack.last(3) }))
      end
    end
  end
end

Rax::Trace.start(root: ENV.fetch("RAX_TRACE_ROOT"), out: ENV.fetch("RAX_TRACE_OUT")) if ENV["RAX_TRACE_OUT"]
