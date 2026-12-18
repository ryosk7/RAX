# frozen_string_literal: true

require "socket"

module Rax
  # A scripted HTTP/1.1 server on 127.0.0.1 for provider and transport
  # tests: no network, no real provider. Each connection takes the next
  # entry of the script:
  #
  #   {status: 200, headers: {...}, chunks: ["...", ...]}  body written chunk
  #                                                        by chunk, then close
  #   {status: 429, headers: {...}, body: "..."}           with Content-Length
  #   {cut: true, chunks: [...]}                           200, chunks, then the
  #                                                        socket closes mid-chunk
  #
  # requests records each request as {path:, headers:, body:}.
  class FakeHTTPServer
    Request = Data.define(:path, :headers, :body)

    attr_reader :requests

    def initialize(script)
      @script = script.dup
      @requests = []
      @server = TCPServer.new("127.0.0.1", 0)
      @thread = Thread.new { serve }
    end

    def url(path = "/v1/messages")
      "http://127.0.0.1:#{@server.addr[1]}#{path}"
    end

    def close
      @server.close
      @thread.join(5)
    end

    private

    def serve
      while (entry = @script.shift)
        socket = @server.accept
        begin
          @requests << read_request(socket)
          respond(socket, entry)
        ensure
          socket.close
        end
      end
    rescue IOError, SystemCallError
      nil
    end

    def read_request(socket)
      path = socket.gets("\r\n").split(" ")[1]
      headers = {}
      while (line = socket.gets("\r\n")) && line != "\r\n"
        name, value = line.chomp.split(":", 2)
        headers[name.downcase] = value.strip
      end
      Request.new(path: path, headers: headers, body: socket.read(headers.fetch("content-length").to_i))
    end

    def respond(socket, entry)
      if entry[:cut]
        socket.write("HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ntransfer-encoding: chunked\r\n\r\n")
        entry[:chunks].each { |chunk| socket.write("#{chunk.bytesize.to_s(16)}\r\n#{chunk}\r\n") }
        socket.write("ff\r\nevent: ") # a chunk that never completes
        return
      end

      status = entry.fetch(:status)
      head = +"HTTP/1.1 #{status} X\r\nconnection: close\r\n"
      (entry[:headers] || {}).each { |name, value| head << "#{name}: #{value}\r\n" }
      if entry.key?(:body)
        head << "content-length: #{entry[:body].bytesize}\r\n\r\n"
        socket.write(head + entry[:body])
      else
        socket.write(head + "\r\n")
        entry.fetch(:chunks).each { |chunk| socket.write(chunk) }
      end
    end
  end
end
