# frozen_string_literal: true

module Rax
  # An incremental Server-Sent Events parser (the event-stream format of the
  # WHATWG HTML standard, section 9.2): bytes go in by chunks of any size,
  # complete events come out. Lines end with CRLF, LF or CR; `data:` lines
  # are joined with LF; one leading space after the colon is removed;
  # comment lines (starting with a colon) and fields other than `event` and
  # `data` are ignored; a blank line dispatches the event. An event cut off
  # by the end of the stream is never dispatched.
  class SSE
    Event = Data.define(:event, :data)

    def initialize
      @buffer = +"".b
      reset
    end

    # Feeds a chunk and yields each event it completes.
    def feed(chunk)
      @buffer << chunk.b
      while (line = next_line)
        dispatched = process(line)
        yield dispatched if dispatched
      end
    end

    private

    def reset
      @event = nil
      @data = nil
    end

    # The next complete line, without its terminator, or nil. A CR at the
    # end of the buffer may be the first half of a CRLF, so it waits.
    def next_line
      index = @buffer.index(/\r\n|\r(?!\z)|\n/n)
      return nil unless index

      line = @buffer.byteslice(0, index)
      length = @buffer.byteslice(index, 2) == "\r\n" ? 2 : 1
      @buffer = @buffer.byteslice(index + length, @buffer.bytesize)
      line.force_encoding(Encoding::UTF_8)
    end

    def process(line)
      if line.empty?
        event = @data && Event.new(event: @event || "message", data: @data)
        reset
        return event
      end
      return nil if line.start_with?(":")

      field, value = line.split(":", 2)
      value = value.delete_prefix(" ") if value
      case field
      when "event" then @event = value || ""
      when "data" then @data = @data ? "#{@data}\n#{value}" : (value || "").dup
      end
      nil
    end
  end
end
