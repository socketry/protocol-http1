# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "protocol/http1/connection"
require "protocol/http1/body/chunked"
require "stringio"

describe Protocol::HTTP1::Connection do
	def connection_for(data, **options)
		subject.new(StringIO.new(data.b), **options)
	end
	
	def request_with(count)
		fields = count.times.map{|index| "x-field-#{index}: value\r\n"}.join
		
		"GET / HTTP/1.1\r\n#{fields}\r\n"
	end
	
	it "has a default field count limit" do
		connection = connection_for("")
		
		expect(connection.field_count_limit).to be == Protocol::HTTP1::DEFAULT_FIELD_COUNT_LIMIT
		expect(Protocol::HTTP1::DEFAULT_FIELD_COUNT_LIMIT).to be == 1024
	end
	
	it "accepts exactly the limit" do
		connection = connection_for(request_with(3), field_count_limit: 3)
		
		authority, method, target, version, headers, body = connection.read_request
		
		expect(headers.fields.size).to be == 3
	end
	
	it "rejects one field over the limit" do
		connection = connection_for(request_with(4), field_count_limit: 3)
		
		expect do
			connection.read_request
		end.to raise_exception(Protocol::HTTP1::FieldCountError, message: be == "Too many header fields!")
	end
	
	it "is a bad request" do
		expect(Protocol::HTTP1::FieldCountError.ancestors).to be(:include?, Protocol::HTTP1::BadRequest)
		expect(Protocol::HTTP1::FieldCountError.ancestors).to be(:include?, Protocol::HTTP::BadRequest)
	end
	
	it "rejects a response with too many fields" do
		fields = 4.times.map{|index| "x-field-#{index}: value\r\n"}.join
		connection = connection_for("HTTP/1.1 204 No Content\r\n#{fields}\r\n", state: :open, field_count_limit: 3)
		
		expect do
			connection.read_response("GET")
		end.to raise_exception(Protocol::HTTP1::FieldCountError)
	end
	
	it "can be raised" do
		connection = connection_for(request_with(2000), field_count_limit: 2000)
		
		authority, method, target, version, headers, body = connection.read_request
		
		expect(headers.fields.size).to be == 2000
	end
	
	[nil, 0, -1, 1.5, "10"].each do |value|
		it "rejects #{value.inspect} as a limit", unique: value.inspect do
			expect do
				connection_for("", field_count_limit: value)
			end.to raise_exception(ArgumentError, message: be =~ /positive integer/)
		end
	end
	
	with "trailers" do
		def body_with_trailers(count, **options)
			trailers = count.times.map{|index| "x-trailer-#{index}: value\r\n"}.join
			connection = connection_for("5\r\nHello\r\n0\r\n#{trailers}\r\n", state: :open, **options)
			
			Protocol::HTTP1::Body::Chunked.new(connection, Protocol::HTTP::Headers.new)
		end
		
		it "accepts exactly the limit" do
			body = body_with_trailers(3, field_count_limit: 3)
			
			expect(body.read).to be == "Hello"
			expect(body.read).to be_nil
		end
		
		it "rejects one field over the limit" do
			body = body_with_trailers(4, field_count_limit: 3)
			
			expect(body.read).to be == "Hello"
			
			expect do
				body.read
			end.to raise_exception(Protocol::HTTP1::FieldCountError, message: be == "Too many trailer fields!")
		ensure
			body&.close
		end
		
		it "counts trailer fields separately from header fields" do
			connection = connection_for("POST / HTTP/1.1\r\nhost: localhost\r\ntransfer-encoding: chunked\r\nx-a: 1\r\n\r\n5\r\nHello\r\n0\r\nx-t1: 1\r\nx-t2: 2\r\nx-t3: 3\r\n\r\n", field_count_limit: 3)
			
			authority, method, target, version, headers, body = connection.read_request
			
			expect(body.read).to be == "Hello"
			expect(body.read).to be_nil
		end
	end
end
