# frozen_string_literal: true

require "test_helper"
require "rax/sse"

module Rax
  class SSETest < Minitest::Test
    def events(*chunks)
      parser = SSE.new
      out = []
      chunks.each { |chunk| parser.feed(chunk) { |event| out << event } }
      out
    end

    def test_parses_events_with_names_and_data
      out = events("event: a\ndata: {\"x\":1}\n\nevent: b\ndata: 2\n\n")
      assert_equal [SSE::Event.new(event: "a", data: "{\"x\":1}"), SSE::Event.new(event: "b", data: "2")], out
    end

    # Chunk boundaries anywhere, including inside a CRLF and a UTF-8 character,
    # give the same events.
    def test_any_chunking_gives_the_same_events
      stream = "event: a\r\ndata: caf\u00e9 \u65e5\r\n\r\n: comment\ndata: x\rdata: y\r\r\nevent: c\ndata:z\n\n".b
      whole = events(stream)
      assert_equal 3, whole.length
      assert_equal "caf\u00e9 \u65e5", whole[0].data
      assert_equal "x\ny", whole[1].data
      assert_equal "message", whole[1].event
      assert_equal "z", whole[2].data
      (1...stream.bytesize).each do |cut|
        assert_equal whole, events(stream.byteslice(0, cut), stream.byteslice(cut, stream.bytesize)), "cut at #{cut}"
      end
      assert_equal whole, events(*stream.each_char.to_a)
    end

    def test_an_event_cut_by_the_end_of_the_stream_is_not_dispatched
      assert_equal [], events("event: a\ndata: 1\n")
      assert_equal [], events("data: 1")
    end

    def test_an_event_without_data_is_not_dispatched
      assert_equal [], events("event: ping\n\n")
    end
  end
end
