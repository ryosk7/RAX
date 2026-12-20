# frozen_string_literal: true

# Two G5' tasks where the answer depends on Ruby's structure, not on text: a grep finds the candidates, and the agent
# must then read each one to tell a call from a local variable, a symbol or a keyword argument. The oracles come from
# Prism, as the guest's Code queries do.

require "prism"
require_relative "tasks"

module G5P
  def self.structure_tasks
    [keywords(stdlib_files), rename_status(orders_files)]
  end

  def self.walk(node)
    stack = [node]
    while (n = stack.pop)
      yield n
      stack.concat(n.compact_child_nodes)
    end
  end

  # Every call to encode that passes keyword arguments; grep finds 86 lines that name encode.
  def self.keywords(std)
    hits = std.flat_map do |path, text|
      found = []
      walk(Prism.parse(text).value) do |n|
        next unless n.is_a?(Prism::CallNode) && n.name == :encode
        found << "#{path}:#{n.location.start_line}" if n.arguments&.arguments&.any?(Prism::KeywordHashNode)
      end
      found
    end.uniq
    { "id" => "s1", "files" => std,
      "prompt" => "Under lib/, find every call to a method named encode that passes keyword arguments (such as " \
                  "x.encode(enc, invalid: :replace)). Reply with one line per call, \"<path>:<line>\", the path as in " \
                  "lib/x.rb and the line where the call starts, and nothing else on those lines." + SUFFIX,
      "check" => lambda do |_files, answer|
        said = answer.scan(%r{lib/[\w/.-]+\.rb:\d+}).uniq
        [[(hits - said).empty?, "missing #{(hits - said).join(', ')}"],
         [(said - hits).empty?, "wrong #{(said - hits).join(', ')}"]]
      end }
  end

  # A small app where status is a method, a writer, a local variable, a parameter, a symbol, a hash key and a string.
  def self.orders_files
    rng = Random.new(7)
    files = {}
    12.times do |i|
      files["app/orders/order_#{i}.rb"] = <<~RUBY
        # frozen_string_literal: true

        # An order keeps its status as a symbol.
        class Order#{i}
          CODES = { new: 0, ready: 1, done: 2 }.freeze

          def initialize(status)
            @status = status
          end

          def status = @status

          def status=(value)
            @status = value
          end

          def status_code = CODES.fetch(status)
        end
      RUBY
    end
    16.times do |i|
      order = "order"
      reads = Array.new(rng.rand(1..3)) { |k| "    seen_#{k} = #{order}.status\n" }.join
      chained = rng.rand(2).zero? ? "    #{order}\n      .status\n      .to_s\n" : "    #{order}.status.to_s\n"
      files["app/reports/report_#{i}.rb"] = <<~RUBY
        # frozen_string_literal: true

        # Prints a line about an order's status.
        class Report#{i}
          def line(#{order})
            status = #{order}.status
        #{reads}    { status: status, label: "status", code: #{order}.status_code }
          end

          def ready?(#{order}) = #{order}.status == :ready && #{order}.respond_to?(:status)

          def reset(#{order})
            #{order}.status = :new
          end

          def text(#{order})
        #{chained}  end
        end
      RUBY
    end
    files
  end

  # Rename the method status to state: its definitions and its calls, nothing else.
  def self.rename_status(app)
    count = 0
    expected = app.to_h do |path, text|
      spots = []
      walk(Prism.parse(text).value) do |n|
        spots << n.name_loc if n.is_a?(Prism::DefNode) && n.name == :status
        spots << n.message_loc if n.is_a?(Prism::CallNode) && n.name == :status
      end
      count += spots.size
      out = text.b
      spots.sort_by(&:start_offset).reverse_each { out[_1.start_offset, _1.length] = "state" }
      [path, out.force_encoding("UTF-8")]
    end
    { "id" => "s2", "files" => app,
      "prompt" => "Under app/, rename the method status to state: every definition of it and every call to it. Leave " \
                  "everything else as it is: status= and status_code, local variables and parameters named status, " \
                  "@status, symbols, hash keys, strings and comments. Reply with the number of places you changed." +
                  SUFFIX,
      "check" => lambda do |files, answer|
        wrong = expected.keys.reject { files[_1] == expected[_1] }
        [[wrong.empty?, "#{wrong.size} files differ: #{wrong.first(3).join(', ')}"],
         [answer.match?(/\b#{count}\b/), "the reply does not say #{count}"]]
      end }
  end
end
