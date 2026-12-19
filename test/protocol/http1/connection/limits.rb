# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "protocol/http1/connection"
require "protocol/http1/body/chunked"
require "stringio"
require "socket"
require "io/stream"

# Conformance tests for the HTTP/1 limits shared with base-http: every limit is inclusive, so a value equal to the limit is accepted and one more is rejected.
AMessageWithLimits = Sus::Shared("a message with limits") do
	let(:line_length_limit) {32}
	let(:head_size_limit) {128}
	let(:field_count_limit) {8}
	
	def connection_for(data, **options)
		Protocol::HTTP1::Connection.new(stream_for(data.b), line_length_limit: line_length_limit, head_size_limit: head_size_limit, field_count_limit: field_count_limit, **options)
	end
	
	# A field line of exactly `size` bytes, including its CRLF.
	def field_line(size, name = "x")
		value = "v" * (size - name.bytesize - 4)
		
		"#{name}: #{value}\r\n"
	end
	
	# Field lines totalling exactly `size` bytes, each between 5 and `line_length_limit` bytes.
	def field_lines(size)
		lines = []
		
		while size > line_length_limit
			# Leave at least 5 bytes, the shortest field line ("x: \r\n"), for the last line:
			length = [line_length_limit, size - 5].min
			lines << field_line(length)
			size -= length
		end
		
		lines << field_line(size) if size > 0
		
		return lines.join
	end
	
	def chunked_body(connection)
		Protocol::HTTP1::Body::Chunked.new(connection, Protocol::HTTP::Headers.new)
	end
	
	with "defaults" do
		it "has the shared default limits" do
			connection = Protocol::HTTP1::Connection.new(StringIO.new)
			
			expect(connection.line_length_limit).to be == Protocol::HTTP1::DEFAULT_LINE_LENGTH_LIMIT
			expect(connection.head_size_limit).to be == Protocol::HTTP1::DEFAULT_HEAD_SIZE_LIMIT
			expect(connection.field_count_limit).to be == Protocol::HTTP1::DEFAULT_FIELD_COUNT_LIMIT
			
			expect(Protocol::HTTP1::DEFAULT_LINE_LENGTH_LIMIT).to be == 8192
			expect(Protocol::HTTP1::DEFAULT_HEAD_SIZE_LIMIT).to be == 32768
			expect(Protocol::HTTP1::DEFAULT_FIELD_COUNT_LIMIT).to be == 1024
		end
		
		it "accepts the deprecated maximum_line_length option" do
			connection = Protocol::HTTP1::Connection.new(StringIO.new, maximum_line_length: 100)
			
			expect(connection.line_length_limit).to be == 100
			expect(connection.maximum_line_length).to be == 100
			expect(Protocol::HTTP1::DEFAULT_MAXIMUM_LINE_LENGTH).to be == Protocol::HTTP1::DEFAULT_LINE_LENGTH_LIMIT
		end
	end
	
	with "line_length_limit" do
		it "accepts a start line of exactly the limit" do
			path = "/" + "a" * (line_length_limit - 16)
			connection = connection_for("GET #{path} HTTP/1.1\r\n\r\n")
			
			expect(connection.read_request[2]).to be == path
		end
		
		it "rejects a start line one byte longer" do
			path = "/" + "a" * (line_length_limit - 15)
			connection = connection_for("GET #{path} HTTP/1.1\r\n\r\n")
			
			expect{connection.read_request}.to raise_exception(Protocol::HTTP1::LineLengthError)
		end
		
		it "accepts a field line of exactly the limit" do
			connection = connection_for("GET / HTTP/1.1\r\n#{field_line(line_length_limit)}\r\n")
			
			expect(connection.read_request[4].fields.first.last.bytesize).to be == line_length_limit - 5
		end
		
		it "rejects a field line one byte longer" do
			connection = connection_for("GET / HTTP/1.1\r\n#{field_line(line_length_limit + 1)}\r\n")
			
			expect{connection.read_request}.to raise_exception(Protocol::HTTP1::LineLengthError, message: be == "Line too long!")
		end
		
		it "rejects an unterminated line as soon as the limit is buffered" do
			input, output = IO.pipe
			connection = Protocol::HTTP1::Connection.new(input, line_length_limit: line_length_limit)
			
			# The line is never terminated and the pipe stays open, so this would block if the limit were not enforced eagerly:
			output.write("x" * line_length_limit)
			
			expect{connection.read_line}.to raise_exception(Protocol::HTTP1::LineLengthError)
		ensure
			input&.close
			output&.close
		end
		
		it "accepts a chunk line of exactly the limit" do
			extension = ";e=" + "x" * (line_length_limit - 6)
			body = chunked_body(connection_for("5#{extension}\r\nHello\r\n0\r\n\r\n", state: :open))
			
			expect(body.read).to be == "Hello"
		end
		
		it "rejects a chunk line one byte longer" do
			extension = ";e=" + "x" * (line_length_limit - 5)
			body = chunked_body(connection_for("5#{extension}\r\nHello\r\n0\r\n\r\n", state: :open))
			
			expect{body.read}.to raise_exception(Protocol::HTTP1::LineLengthError)
		ensure
			body&.close
		end
	end
	
	with "head_size_limit" do
		let(:start_line) {"GET / HTTP/1.1\r\n"}
		
		it "accepts a head of exactly the limit" do
			head = start_line + field_lines(head_size_limit - start_line.bytesize - 2) + "\r\n"
			expect(head.bytesize).to be == head_size_limit
			
			connection = connection_for(head)
			
			expect(connection.read_request[1]).to be == "GET"
		end
		
		it "rejects a head one byte larger" do
			head = start_line + field_lines(head_size_limit - start_line.bytesize - 1) + "\r\n"
			expect(head.bytesize).to be == head_size_limit + 1
			
			connection = connection_for(head)
			
			expect{connection.read_request}.to raise_exception(Protocol::HTTP1::HeadSizeError, message: be == "Head too large!")
		end
		
		it "rejects a head whose final empty line exceeds the limit" do
			head = start_line + field_lines(head_size_limit - start_line.bytesize) + "\r\n"
			connection = connection_for(head)
			
			expect{connection.read_request}.to raise_exception(Protocol::HTTP1::HeadSizeError)
		end
		
		it "accepts a trailer section of exactly the limit, regardless of the head's size" do
			prefix = "POST / HTTP/1.1\r\ntransfer-encoding: chunked\r\n"
			head = prefix + field_lines(head_size_limit - prefix.bytesize - 2) + "\r\n"
			expect(head.bytesize).to be == head_size_limit
			
			trailer = field_lines(head_size_limit - 2) + "\r\n"
			connection = connection_for(head + "5\r\nHello\r\n0\r\n" + trailer)
			
			body = connection.read_request[5]
			expect(body.read).to be == "Hello"
			expect(body.read).to be_nil
		end
		
		it "rejects a trailer section one byte larger" do
			trailer = field_lines(head_size_limit - 1) + "\r\n"
			body = chunked_body(connection_for("5\r\nHello\r\n0\r\n" + trailer, state: :open))
			
			expect(body.read).to be == "Hello"
			expect{body.read}.to raise_exception(Protocol::HTTP1::HeadSizeError, message: be == "Trailer section too large!")
		ensure
			body&.close
		end
		
		it "does not limit body data" do
			content = "x" * (head_size_limit * 4)
			connection = connection_for("POST / HTTP/1.1\r\ncontent-length: #{content.bytesize}\r\n\r\n#{content}")
			
			expect(connection.read_request[5].join).to be == content
		end
		
		it "limits each head on a persistent connection separately" do
			head = start_line + field_lines(head_size_limit - start_line.bytesize - 2) + "\r\n"
			local, remote = Socket.pair(:UNIX, :STREAM)
			remote.write(head + head)
			connection = Protocol::HTTP1::Connection.new(local, line_length_limit: line_length_limit, head_size_limit: head_size_limit, field_count_limit: field_count_limit)
			
			connection.read_request
			connection.write_response("HTTP/1.1", 204, {})
			connection.write_body("HTTP/1.1", nil)
			
			expect(connection.read_request[1]).to be == "GET"
		ensure
			local&.close
			remote&.close
		end
	end
	
	with "field_count_limit" do
		let(:field_count_limit) {3}
		
		it "counts header and trailer fields separately" do
			head = "POST / HTTP/1.1\r\ntransfer-encoding: chunked\r\nx-a: 1\r\nx-b: 2\r\n\r\n"
			trailer = "x-c: 3\r\nx-d: 4\r\nx-e: 5\r\n\r\n"
			connection = connection_for(head + "5\r\nHello\r\n0\r\n" + trailer)
			
			body = connection.read_request[5]
			expect(body.read).to be == "Hello"
			expect(body.read).to be_nil
		end
	end
	
	with "responses" do
		it "limits the length of a response line" do
			connection = connection_for("HTTP/1.1 200 #{"O" * line_length_limit}\r\n\r\n", state: :open)
			
			expect{connection.read_response("GET")}.to raise_exception(Protocol::HTTP1::LineLengthError)
		end
		
		it "limits the size of a response head" do
			status_line = "HTTP/1.1 204 No Content\r\n"
			head = status_line + field_lines(head_size_limit - status_line.bytesize - 1) + "\r\n"
			connection = connection_for(head, state: :open)
			
			expect{connection.read_response("GET")}.to raise_exception(Protocol::HTTP1::HeadSizeError)
		end
		
		it "accepts a response head of exactly the limit" do
			status_line = "HTTP/1.1 204 No Content\r\n"
			head = status_line + field_lines(head_size_limit - status_line.bytesize - 2) + "\r\n"
			connection = connection_for(head, state: :open)
			
			expect(connection.read_response("GET")[1]).to be == 204
		end
	end
	
	with "errors" do
		it "treats every limit error as a bad request" do
			[Protocol::HTTP1::LineLengthError, Protocol::HTTP1::HeadSizeError, Protocol::HTTP1::FieldCountError].each do |error|
				expect(error.ancestors).to be(:include?, Protocol::HTTP::BadRequest)
			end
		end
	end
	
	with "a line whose CRLF straddles the limit" do
		it "rejects a start line one byte longer" do
			# The CR is the last byte within the limit, and the LF is one byte beyond it:
			path = "/" + "a" * (line_length_limit - 15)
			connection = connection_for("GET #{path} HTTP/1.1\r\n\r\n")
			
			expect{connection.read_request}.to raise_exception(Protocol::HTTP1::LineLengthError)
		end
		
		it "rejects a head whose final empty line straddles the limit" do
			start_line = "GET / HTTP/1.1\r\n"
			head = start_line + field_lines(head_size_limit - start_line.bytesize - 1) + "\r\n"
			expect(head.bytesize).to be == head_size_limit + 1
			
			expect{connection_for(head).read_request}.to raise_exception(Protocol::HTTP1::HeadSizeError)
		end
		
		it "rejects a head whose field line straddles the limit" do
			start_line = "GET / HTTP/1.1\r\n"
			# The last field line ends one byte past the head's budget, and more fields follow:
			head = start_line + field_lines(head_size_limit - start_line.bytesize + 1) + "x: v\r\n\r\n"
			
			expect{connection_for(head).read_request}.to raise_exception(Protocol::HTTP1::HeadSizeError)
		end
		
		it "rejects a trailer section whose field line straddles the limit" do
			trailer = field_lines(head_size_limit + 1) + "x: v\r\n\r\n"
			body = Protocol::HTTP1::Body::Chunked.new(connection_for("5\r\nHello\r\n0\r\n" + trailer, state: :open), Protocol::HTTP::Headers.new)
			
			expect(body.read).to be == "Hello"
			expect{body.read}.to raise_exception(Protocol::HTTP1::HeadSizeError)
		ensure
			body&.close
		end
	end
end

describe Protocol::HTTP1::Connection do
	with "a string stream" do
		def stream_for(data)
			StringIO.new(data)
		end
		
		it_behaves_like AMessageWithLimits
	end
	
	with "a buffered socket stream" do
		def stream_for(data)
			local, remote = Socket.pair(:UNIX, :STREAM)
			(@sockets ||= []) << local << remote
			
			remote.write(data)
			remote.close_write
			
			IO::Stream::Buffered.wrap(local)
		end
		
		def after(error = nil)
			@sockets&.each(&:close)
			super
		end
		
		it_behaves_like AMessageWithLimits
	end
end
