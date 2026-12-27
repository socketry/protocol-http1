# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2019-2026, by Samuel Williams.
# Copyright, 2019, by Brian Morearty.
# Copyright, 2020, by Bruno Sutic.
# Copyright, 2024, by Thomas Morgan.

require "protocol/http1/connection"
require "protocol/http/body/buffered"
require "protocol/http/body/writable"

require "connection_context"

describe Protocol::HTTP1::Connection do
	include_context ConnectionContext
	
	with "#read_line?" do
		it "reads a line from the stream" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
			client.stream.close
			
			expect(server.read_line?).to be == "GET / HTTP/1.1"
			expect(server.read_line?).to be == "Host: localhost"
			expect(server.read_line?).to be == ""
			expect(server.read_line?).to be_nil
		end
		
		it "raises LineLengthError if line is too long" do
			# We create a thread since the write is liable to block until we try to read:
			thread = Thread.new do
				client.stream.write "GET / HTTP/1.#{"1" * 10000}"
				client.stream.close
			end
			
			expect do
				server.read_line?
			end.to raise_exception(Protocol::HTTP1::LineLengthError)
		ensure
			thread.join
		end
		
		it "raises ProtocolError if line is not terminated properly" do
			client.stream.write "GET / HTTP/1.1\r"
			client.stream.close
			
			expect do
				server.read_line?
			end.to raise_exception(Protocol::HTTP1::ProtocolError)
		end
		
		it "returns nil on Errno::ECONNRESET" do
			expect(server.stream).to receive(:gets).and_raise(Errno::ECONNRESET)
			
			expect(server.read_line?).to be_nil
		end
	end
	
	with "remote connection errors" do
		[Errno::EPIPE, Errno::ECONNRESET].each do |error_class|
			it "maps #{error_class} while writing to RemoteError", unique: error_class.name do
				server.open!
				
				expect(server.stream).to receive(:write).and_raise(error_class)
				
				expect do
					server.write_response("HTTP/1.1", 200, {})
				end.to raise_exception(Protocol::HTTP::RemoteError).and(
					have_attributes(
						message: be == "Remote connection closed during write!",
						cause: be_a(error_class)
					)
				)
			end
			
			it "maps #{error_class} while reading to RemoteError", unique: error_class.name do
				expect(server.stream).to receive(:readpartial).and_raise(error_class)
				
				expect do
					server.readpartial(1)
				end.to raise_exception(Protocol::HTTP::RemoteError).and(
					have_attributes(
						message: be == "Remote connection closed during readpartial!",
						cause: be_a(error_class)
					)
				)
			end
		end
	end
	
	with "#read_request" do
		it "reads request without body" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n"
			client.stream.close
			
			expect(server).to receive(:read_request_line)
			
			authority, method, target, version, headers, body = server.read_request
			
			expect(authority).to be == "localhost"
			expect(method).to be == "GET"
			expect(target).to be == "/"
			expect(version).to be == "HTTP/1.1"
			expect(headers).to be == {}
			expect(body).to be_nil
			
			expect(server).to be(:persistent)
		end
		
		it "reads request without body after closing connection" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nAccept: */*\r\nHeader-0: value 1\r\n\r\n"
			client.stream.close
			
			authority, method, target, version, headers, body = server.read_request
			
			expect(authority).to be == "localhost"
			expect(method).to be == "GET"
			expect(target).to be == "/"
			expect(version).to be == "HTTP/1.1"
			expect(headers).to be == {"accept" => ["*/*"], "header-0" => ["value 1"]}
			expect(body).to be_nil
			
			expect(server).to be(:persistent)
		end
		
		it "reads request with fixed body" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 11\r\n\r\nHello World"
			client.stream.close
			
			authority, method, target, version, headers, body = server.read_request
			
			expect(authority).to be == "localhost"
			expect(method).to be == "GET"
			expect(target).to be == "/"
			expect(version).to be == "HTTP/1.1"
			expect(headers).to be == {}
			expect(body.join).to be == "Hello World"
			
			expect(server).to be(:persistent)
		end
		
		it "reads request with chunked body" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n"
			client.stream.close
			
			authority, method, target, version, headers, body = server.read_request
			
			expect(authority).to be == "localhost"
			expect(method).to be == "GET"
			expect(target).to be == "/"
			expect(version).to be == "HTTP/1.1"
			expect(headers).to be == {}
			expect(body.join).to be == "Hello World"
			
			expect(server).to be(:persistent?, version, method, headers)
			expect(server).to be(:persistent)
		end
		
		it "reads request with chunked body and trailer" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\nTrailer: etag\r\n\r\nb\r\nHello World\r\n0\r\nETag: abcd\r\n\r\n"
			client.stream.close
			
			authority, method, target, version, headers, body = server.read_request
			
			expect(body.join).to be == "Hello World"
			expect(headers).to be == {"trailer" => ["etag"], "etag" => "abcd"}
			
			expect(server).to be(:persistent)
		end
		
		it "fails with HTTP/1.0 request with transfer-encoding" do
			# RFC 9112 Section 6.1: a recipient MUST treat an HTTP/1.0 message containing Transfer-Encoding as faulty framing.
			client.stream.write "GET / HTTP/1.0\r\nHost: localhost\r\nConnection: keep-alive\r\nTransfer-Encoding: chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /HTTP\/1.0/)
			
			expect(server).not.to be(:persistent)
		end
		
		it "fails with HTTP/1.0 request with transfer-encoding and content-length" do
			client.stream.write "GET / HTTP/1.0\r\nHost: localhost\r\nConnection: keep-alive\r\nContent-Length: 11\r\nTransfer-Encoding: chunked\r\n\r\nHello World"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::BadRequest)
			
			expect(server).not.to be(:persistent)
		end
		
		it "fails with request whose final transfer-encoding is not chunked" do
			# RFC 9112 Section 6.3: the server MUST respond with 400 and close the connection, since the body length cannot be determined reliably.
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: gzip\r\n\r\nHello World"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /chunked/)
			
			expect(server).not.to be(:persistent)
		end
		
		it "fails with request where chunked is not the final transfer-encoding" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked, gzip\r\n\r\nb\r\nHello World\r\n0\r\n\r\n"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::BadRequest)
			
			expect(server).not.to be(:persistent)
		end
		
		it "fails with request where chunked is preceded by another transfer-encoding" do
			# RFC 9112 Section 6.1: a server that receives a transfer coding it does not understand SHOULD reject the request, rather than silently handing the application a still-encoded body.
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: gzip, chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /must be chunked/)
			
			expect(server).not.to be(:persistent)
		end
		
		it "fails with request with duplicate chunked transfer-encoding" do
			# RFC 9112 Section 7.1: chunked MUST NOT be applied more than once to a message body.
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked, chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /more than once/)
			
			expect(server).not.to be(:persistent)
		end
		
		it "fails with request with multiple chunked transfer-encoding headers" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /more than once/)
			
			expect(server).not.to be(:persistent)
		end
		
		it "fails with request containing both transfer-encoding and content-length" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 11\r\nTransfer-Encoding: chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::BadRequest)
			
			expect(server).not.to be(:persistent)
		end
		
		it "reads request with CONNECT method" do
			client.stream.write "CONNECT localhost:443 HTTP/1.1\r\nHost: localhost\r\n\r\n"
			client.stream.close
			
			authority, method, target, version, headers, body = server.read_request
			
			expect(authority).to be == "localhost"
			expect(method).to be == "CONNECT"
			expect(target).to be == "localhost:443"
			expect(version).to be == "HTTP/1.1"
			expect(headers).to be == {}
			expect(body).to be_a(Protocol::HTTP1::Body::Remainder)
			expect(server).not.to be(:persistent?, version, method, headers)
		end
		
		it "fails with broken request" do
			client.stream.write "Accept: */*\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::InvalidRequest)
		end
		
		it "fails with missing version" do
			client.stream.write "GET foo\r\n"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::InvalidRequest)
		end
		
		["HTTP/0.9", "HTTP/2.0", "HTTP/1x1", "http/1.1"].each do |version|
			it "fails with unsupported version #{version}", unique: version do
				client.stream.write "GET / #{version}\r\nHost: localhost\r\n\r\n"
				client.stream.close
				
				expect do
					server.read_request
				end.to raise_exception(Protocol::HTTP1::InvalidRequest)
			end
		end
		
		it "reads request with unknown HTTP/1.x minor version" do
			# RFC 9110 Section 2.5: a recipient treats an unknown minor version as the highest minor version it supports.
			client.stream.write "GET / HTTP/1.2\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n"
			client.stream.close
			
			authority, method, target, version, headers, body = server.read_request
			
			expect(version).to be == "HTTP/1.2"
			expect(body).to be_nil
			expect(server).to be(:persistent)
		end
		
		it "yields to block" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n"
			client.stream.close
			
			result = server.read_request do |authority, method, target, version, headers, body|
				expect(authority).to be == "localhost"
				expect(method).to be == "GET"
				expect(target).to be == "/"
				expect(version).to be == "HTTP/1.1"
				expect(headers).to be == {}
				expect(body).to be_nil
				
				:yielded
			end
			
			expect(result).to be == :yielded
		end
	end
	
	with "#write_response" do
		it "uses the standard status description" do
			server.open!
			server.write_response("HTTP/1.1", 418, {})
			server.close
			
			expect(client.stream.read).to be == "HTTP/1.1 418 I'm a Teapot\r\n"
		end
		
		it "fails to write a response with invalid header name" do
			server.open!
			
			invalid_header_names = [
				"foo bar",
				"foo:bar",
				"foo: bar",
				"foo bar:baz",
				'foo\r\nbar',
				'foo\nbar',
				'foo\rbar',
			]
			
			invalid_header_names.each do |name|
				expect(name).not.to be =~ Protocol::HTTP1::VALID_FIELD_NAME
				
				expect do
					server.write_response("HTTP/1.1", 200, {name => "baz"}, [])
				end.to raise_exception(Protocol::HTTP1::BadHeader)
			end
		end
	end
	
	with "#write_interim_response" do
		it "can write iterm response" do
			server.open!
			
			server.write_interim_response("HTTP/1.1", 100, {})
			server.close
			
			expect(client.stream.read).to be == "HTTP/1.1 100 Continue\r\n\r\n"
		end
		
		it "can write an interim response without headers" do
			server.open!
			
			server.write_interim_response("HTTP/1.1", 100)
			server.write_interim_response("HTTP/1.1", 102, nil)
			server.close
			
			expect(client.stream.read).to be == "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 102 Processing\r\n\r\n"
		end
		
		it "can write an interim response with headers" do
			server.open!
			
			server.write_interim_response("HTTP/1.1", 103, {"link" => "</style.css>; rel=preload"})
			server.close
			
			expect(client.stream.read).to be == "HTTP/1.1 103 Early Hints\r\nlink: </style.css>; rel=preload\r\n\r\n"
		end
		
		it "does not write an interim response for HTTP/1.0" do
			server.open!
			
			server.write_interim_response("HTTP/1.0", 100)
			server.write_interim_response("HTTP/1.0", 103, {"link" => "</style.css>; rel=preload"})
			server.write_response("HTTP/1.0", 200, {}, nil)
			server.close
			
			expect(client.stream.read).to be == "HTTP/1.0 200 OK\r\n"
		end
	end
	
	with "#persistent?" do
		describe "HTTP 1.0" do
			it "should not be persistent by default" do
				expect(server).not.to be(:persistent?, "HTTP/1.0", "GET", {})
			end
			
			it "should be persistent if connection: keep-alive is set" do
				headers = Protocol::HTTP::Headers[
					"connection" => "keep-alive"
				]
				
				expect(server).to be(:persistent?, "HTTP/1.0", "GET", headers)
			end
			
			it "should allow case-insensitive 'connection' value" do
				headers = Protocol::HTTP::Headers[
					"connection" => "Keep-Alive"
				]
				
				expect(server).to be(:persistent?, "HTTP/1.0", "GET", headers)
			end
		end
		
		describe "HTTP 1.1" do
			it "should be persistent by default" do
				expect(server).to be(:persistent?, "HTTP/1.1", "GET", {})
			end
			
			it "should not be persistent if connection: close is set" do
				headers = Protocol::HTTP::Headers[
					"connection" => "close"
				]
				
				expect(server).not.to be(:persistent?, "HTTP/1.1", "GET", headers)
			end
			
			it "should allow case-insensitive 'connection' value" do
				headers = Protocol::HTTP::Headers[
					"connection" => "Close"
				]
				
				expect(server).not.to be(:persistent?, "HTTP/1.1", "GET", headers)
			end
		end
	end
	
	with "#read_response" do
		it "should read successful response" do
			client.open!
			
			server.stream.write("HTTP/1.1 200 Hello\r\nContent-Length: 0\r\n\r\n")
			server.stream.close
			
			expect(client).to receive(:read_response_line)
			
			version, status, reason, headers, body = client.read_response("GET")
			
			expect(version).to be == "HTTP/1.1"
			expect(status).to be == 200
			expect(reason).to be == "Hello"
			expect(headers).to be == {}
			expect(body).to be_nil
		end
		
		it "should yield to block" do
			client.open!
			
			server.stream.write("HTTP/1.1 200 Hello\r\nContent-Length: 0\r\n\r\n")
			server.stream.close
			
			result = client.read_response("GET") do |version, status, reason, headers, body|
				expect(version).to be == "HTTP/1.1"
				expect(status).to be == 200
				expect(reason).to be == "Hello"
				expect(headers).to be == {}
				expect(body).to be_nil
				
				:yielded
			end
			
			expect(result).to be == :yielded
		end
		
		["http/1.1", "HTTP/2.0", "HTTP/1x1", "HTTP/0.9"].each do |version|
			it "should fail with unsupported version #{version}", unique: version do
				client.open!
				
				# RFC 9112 Section 2.3: the HTTP-version is case-sensitive.
				server.stream.write("#{version} 200 OK\r\nContent-Length: 0\r\n\r\n")
				server.stream.close
				
				expect do
					client.read_response("GET")
				end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /version/)
			end
		end
		
		it "should read response with unknown HTTP/1.x minor version" do
			client.open!
			
			server.stream.write("HTTP/1.2 200 OK\r\nContent-Length: 0\r\n\r\n")
			server.stream.close
			
			version, status, reason, headers, body = client.read_response("GET")
			
			expect(version).to be == "HTTP/1.2"
			expect(status).to be == 200
			expect(body).to be_nil
		end
		
		it "should read chunked response" do
			client.open!
			
			server.stream.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n")
			server.stream.close
			
			version, status, reason, headers, body = client.read_response("GET")
			
			expect(headers).to be == {}
			expect(body.join).to be == "Hello World"
			expect(client).to be(:persistent)
		end
		
		it "should read response with non-chunked transfer-encoding until closed" do
			client.open!
			
			# RFC 9112 Section 6.3: for a response, the body is delimited by closing the connection.
			server.stream.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\nHello World")
			server.stream.close
			
			version, status, reason, headers, body = client.read_response("GET")
			
			expect(body).to be_a(Protocol::HTTP1::Body::Remainder)
			expect(body.join).to be == "Hello World"
			expect(client).not.to be(:persistent)
		end
		
		it "should read response where chunked is preceded by another transfer-encoding" do
			client.open!
			
			# RFC 9112 Section 6.1: chunked is the final encoding, so the body is chunked; the application is responsible for the remaining gzip transfer coding.
			server.stream.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip, chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n")
			server.stream.close
			
			version, status, reason, headers, body = client.read_response("GET")
			
			expect(body).to be_a(Protocol::HTTP1::Body::Chunked)
			expect(body.join).to be == "Hello World"
			expect(client).to be(:persistent)
		end
		
		it "should fail with response with duplicate chunked transfer-encoding" do
			client.open!
			
			# RFC 9112 Section 7.1: chunked MUST NOT be applied more than once to a message body.
			server.stream.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked, chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n")
			server.stream.close
			
			expect do
				client.read_response("GET")
			end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /more than once/)
			
			expect(client).not.to be(:persistent)
		end
		
		it "should fail with response with multiple chunked transfer-encoding headers" do
			client.open!
			
			server.stream.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n")
			server.stream.close
			
			expect do
				client.read_response("GET")
			end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /more than once/)
			
			expect(client).not.to be(:persistent)
		end
		
		it "should fail with HTTP/1.0 response with transfer-encoding" do
			client.open!
			
			server.stream.write("HTTP/1.0 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: chunked\r\n\r\nb\r\nHello World\r\n0\r\n\r\n")
			server.stream.close
			
			expect do
				client.read_response("GET")
			end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /HTTP\/1.0/)
			
			expect(client).not.to be(:persistent)
		end
	end
	
	with "#read_response_body" do
		with "GET" do
			it "should ignore body for informational responses" do
				body = client.read_response_body("GET", 100, {"content-length" => "10"})
				expect(body).to be_nil
				expect(client.persistent).to be == true
			end
			
			it "should ignore body for no content responses" do
				expect(client.read_response_body("GET", 204, {})).to be_nil
			end
			
			it "should handle non-chunked transfer-encoding" do
				body = client.read_response_body("GET", 200, {"transfer-encoding" => ["identity"]})
				expect(body).to be_a(::Protocol::HTTP1::Body::Remainder)
				expect(client.persistent).to be == false
			end
			
			it "should be an error if both transfer-encoding and content-length is set" do
				expect do
					client.read_response_body("GET", 200, {"content-length" => "10", "transfer-encoding" => ["chunked"]})
				end.to raise_exception(Protocol::HTTP1::BadRequest)
			end
		end
		
		with "HEAD" do
			it "can read length of head response" do
				client.open!
				
				body = client.read_response_body("HEAD", 200, {"content-length" => "3773"})
				
				expect(body).to be_a ::Protocol::HTTP::Body::Head
				expect(body.length).to be == 3773
				expect(body.read).to be_nil
			end
			
			it "ignores zero length body" do
				body = client.read_response_body("HEAD", 200, {"content-length" => "0"})
				
				expect(body).to be_nil
			end
			
			it "raises error if content-length is invalid" do
				expect do
					client.read_response_body("HEAD", 200, {"content-length" => "foo"})
				end.to raise_exception(Protocol::HTTP1::BadRequest)
			end
		end
		
		with "CONNECT" do
			it "should ignore body for informational responses" do
				expect(client.read_response_body("CONNECT", 200, {})).to be_a(Protocol::HTTP1::Body::Remainder)
			end
		end
	end
	
	with "#read_body" do
		# Callers using the original signature do not pass a version, so framing must still be validated without it.
		it "reads chunked request body without a version" do
			body = server.read_body({"transfer-encoding" => ["chunked"]}, true)
			
			expect(body).to be_a(Protocol::HTTP1::Body::Chunked)
			expect(server).to be(:persistent)
		end
		
		it "fails with non-chunked request transfer-encoding without a version" do
			expect do
				server.read_body({"transfer-encoding" => ["gzip"]}, true)
			end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /must be chunked/)
			
			expect(server).not.to be(:persistent)
		end
		
		it "uses request framing by default" do
			expect(server.read_body({})).to be_nil
			
			expect do
				server.read_body({"transfer-encoding" => ["gzip"]})
			end.to raise_exception(Protocol::HTTP1::BadRequest, message: be =~ /must be chunked/)
		end
		
		it "reads non-chunked response transfer-encoding until closed without a version" do
			body = client.read_body({"transfer-encoding" => ["gzip"]}, false)
			
			expect(body).to be_a(Protocol::HTTP1::Body::Remainder)
			expect(client).not.to be(:persistent)
		end
	end
	
	with "#write_chunked_body" do
		let(:chunks) {["Hello", "World"]}
		let(:body) {::Protocol::HTTP::Body::Buffered.wrap(chunks)}
		
		before do
			server.open!
			client.open!
		end
		
		it "can generate and read chunked response" do
			server.write_chunked_body(body, false)
			server.close
			
			headers = client.read_headers
			expect(headers).to be == [["transfer-encoding", "chunked"]]
			
			body = client.read_body(headers, false)
			expect(body.join).to be == chunks.join
		end
		
		it "can generate and read trailer" do
			chunks = ["Hello", "World"]
			
			server.write_headers({"trailer" => "etag"})
			server.write_chunked_body(body, false, {"etag" => "abcd"})
			server.close
			
			headers = client.read_headers
			expect(headers).to be == [["trailer", "etag"], ["transfer-encoding", "chunked"]]
			
			body = client.read_body(headers, false)
			expect(body.join).to be == chunks.join
			
			expect(headers).to have_keys("etag")
		end
		
		with "HEAD request" do
			it "can generate and read chunked response" do
				server.write_chunked_body(body, true)
				server.close
				
				headers = client.read_headers
				expect(headers).to be == [["transfer-encoding", "chunked"]]
				
				body = client.read_response_body("HEAD", 200, headers)
				expect(body).to be_nil
			end
		end
		
		with "incomplete body" do
			# Like `Async::Stop`, this is not a `StandardError`:
			let(:stopped) {Class.new(Exception)}
			
			let(:body) do
				::Protocol::HTTP::Body::Writable.new.tap do |body|
					body.write("Hello")
				end
			end
			
			before do
				# The remote end has already finished, e.g. the response was read before the request body was written:
				server.receive_end_stream!
			end
			
			it "is not persistent if writing the body fails" do
				expect(body).to receive(:read).and_raise(IOError, "Body failed!")
				
				expect do
					server.write_chunked_body(body, false)
				end.to raise_exception(IOError)
				
				expect(server).not.to be(:persistent)
				expect(server).to be(:closed?)
				expect(server).not.to be(:idle?)
			end
			
			it "is not persistent if writing the body is stopped" do
				expect(body).to receive(:read).and_raise(stopped)
				
				expect do
					server.write_chunked_body(body, false)
				end.to raise_exception(stopped)
				
				expect(server).not.to be(:persistent)
				expect(server).to be(:closed?)
				expect(server).not.to be(:idle?)
			end
		end
	end
	
	with "#write_error" do
		let(:response) {"HTTP/1.1 413 Content Too Large\r\nconnection: close\r\ncontent-length: 9\r\n\r\ntoo large"}
		
		before do
			client.open!
		end
		
		it "is nil if nothing failed" do
			client.write_body("HTTP/1.1", ::Protocol::HTTP::Body::Buffered.wrap(["Hello"]))
			
			expect(client.write_error).to be_nil
			expect(client.persistent).to be == true
		end
		
		it "records the error and keeps a response which was already sent readable" do
			# The server answers before reading the request body, and closes the connection:
			server.stream.write(response)
			server.stream.close
			
			expect do
				client.write_body("HTTP/1.1", ::Protocol::HTTP::Body::Buffered.wrap(["x" * 1024] * 1024))
			end.to raise_exception(Protocol::HTTP::RemoteError)
			
			expect(client.write_error).to be_a(Protocol::HTTP::RemoteError)
			expect(client.write_error.cause).to be_a(Errno::EPIPE)
			expect(client.persistent).to be == false
			expect(client).to be(:half_closed_local?)
			
			version, status, reason, headers, body = client.read_response("POST")
			
			expect(status).to be == 413
			expect(body.join).to be == "too large"
			expect(client).to be(:closed?)
		end
		
		it "keeps the first error" do
			server.stream.close
			
			expect{client.write_body("HTTP/1.1", ::Protocol::HTTP::Body::Buffered.wrap(["Hello"]))}.to raise_exception(Protocol::HTTP::RemoteError)
			error = client.write_error
			
			expect{client.send(:write_stream, "World")}.to raise_exception(Protocol::HTTP::RemoteError)
			expect(client.write_error).to be_equal(error)
		end
		
		it "records an error raised by flushing the stream" do
			mock(client.stream) do |mock|
				mock.replace(:flush){raise Errno::ECONNRESET}
			end
			
			expect{client.send(:flush_stream)}.to raise_exception(Protocol::HTTP::RemoteError, message: be =~ /flush/)
			
			expect(client.write_error.cause).to be_a(Errno::ECONNRESET)
			expect(client.persistent).to be == false
		end
		
		it "records an error raised by closing the stream for writing" do
			mock(client.stream) do |mock|
				mock.replace(:close_write){raise IOError, "closed stream"}
			end
			
			expect{client.send(:close_write_stream)}.to raise_exception(IOError)
			
			expect(client.write_error).to be_a(IOError)
			expect(client.persistent).to be == false
		end
		
		it "is not persistent if writing an empty body fails after the response was read" do
			server.stream.write("HTTP/1.1 200 OK\r\ncontent-length: 0\r\n\r\n")
			server.stream.close
			
			version, status, reason, headers, body = client.read_response("GET")
			expect(status).to be == 200
			expect(client).to be(:half_closed_remote?)
			
			expect do
				client.write_empty_body
			end.to raise_exception(Protocol::HTTP::RemoteError)
			
			# Previously, the connection returned to the idle state, as if it could be reused:
			expect(client.persistent).to be == false
			expect(client).to be(:closed?)
		end
		
		it "ends the output even if closing the body fails" do
			body = ::Protocol::HTTP::Body::Buffered.wrap(["Hello"])
			def body.close(error = nil) = raise(ArgumentError, "Closing failed!")
			
			expect{client.write_body("HTTP/1.1", body)}.to raise_exception(ArgumentError)
			
			# Previously, the connection stayed open, as if the body was still being written:
			expect(client).to be(:half_closed_local?)
		end
		
		it "ends the output even if closing a chunked body fails" do
			body = ::Protocol::HTTP::Body::Buffered.wrap(["Hello"])
			def body.length = nil
			def body.close(error = nil) = raise(ArgumentError, "Closing failed!")
			
			expect{client.write_body("HTTP/1.1", body)}.to raise_exception(ArgumentError)
			
			expect(client).to be(:half_closed_local?)
		end
		
		it "does not record an error raised by the body" do
			body = ::Protocol::HTTP::Body::Readable.new
			def body.read = raise(Protocol::HTTP::RemoteError, "Upstream closed!")
			
			expect do
				client.write_body("HTTP/1.1", body)
			end.to raise_exception(Protocol::HTTP::RemoteError, message: be == "Upstream closed!")
			
			expect(client.write_error).to be_nil
			expect(client.persistent).to be == false
		end
	end
	
	with "#write_fixed_length_body" do
		let(:chunks) {["Hello", "World"]}
		let(:body) {::Protocol::HTTP::Body::Buffered.wrap(chunks)}
		
		before do
			server.open!
			client.open!
		end
		
		it "can generate a valid response" do
			server.write_fixed_length_body(body, 10, false)
			server.close
			
			headers = client.read_headers
			expect(headers).to be == [["content-length", "10"]]
			
			body = client.read_body(headers, false)
			expect(body.join).to be == chunks.join
		end
		
		with "a length smaller than stream size" do
			it "raises an error" do
				expect do
					server.write_fixed_length_body(body, 100, false)
				end.to raise_exception(Protocol::HTTP1::ContentLengthError)
			end
		end
		
		with "a length larger than stream size" do
			it "raises an error" do
				expect do
					server.write_fixed_length_body(body, 1, false)
				end.to raise_exception(Protocol::HTTP1::ContentLengthError)
			end
		end
		
		with "HEAD request" do
			it "can generate a valid response" do
				server.write_fixed_length_body(body, 10, true)
				server.close
				
				headers = client.read_headers
				expect(headers).to be == [["content-length", "10"]]
				
				body = client.read_response_body("HEAD", 200, headers)
				expect(body).to be_a(Protocol::HTTP::Body::Head)
				expect(body.length).to be == 10
				expect(body.read).to be_nil
			end
		end
		
		with "incomplete body" do
			# Like `Async::Stop`, this is not a `StandardError`:
			let(:stopped) {Class.new(Exception)}
			
			let(:body) do
				::Protocol::HTTP::Body::Writable.new.tap do |body|
					body.write("Hello")
				end
			end
			
			before do
				# The remote end has already finished, e.g. the response was read before the request body was written:
				server.receive_end_stream!
			end
			
			it "is not persistent if writing the body fails" do
				expect(body).to receive(:read).and_raise(IOError, "Body failed!")
				
				expect do
					server.write_fixed_length_body(body, 10, false)
				end.to raise_exception(IOError)
				
				expect(server).not.to be(:persistent)
				expect(server).to be(:closed?)
				expect(server).not.to be(:idle?)
			end
			
			it "is not persistent if writing the body is stopped" do
				expect(body).to receive(:read).and_raise(stopped)
				
				expect do
					server.write_fixed_length_body(body, 10, false)
				end.to raise_exception(stopped)
				
				expect(server).not.to be(:persistent)
				expect(server).to be(:closed?)
				expect(server).not.to be(:idle?)
			end
		end
	end
	
	with "#write_upgrade_body" do
		let(:body) {::Protocol::HTTP::Body::Buffered.new(["Hello ", "World!"])}
		
		before do
			server.open!
			client.open!
		end
		
		it "can generate and read upgrade response" do
			server.write_upgrade_body("text", body)
			server.close
			
			headers = client.read_headers
			expect(headers).to have_keys(
				"connection" => be == ["upgrade"],
				"upgrade" => be == ["text"]
			)
			
			body = client.read_body(headers, false)
			expect(body.join).to be == "Hello World!"
		end
	end
	
	with "#write_tunnel_body" do
		let(:body) {::Protocol::HTTP::Body::Buffered.new(["Hello ", "World!"])}
		
		before do
			server.open!
			client.open!
		end
		
		it "can generate and read tunnel response" do
			server.write_tunnel_body("HTTP/1.1", body)
			server.close
			
			headers = client.read_headers
			expect(headers).to have_keys(
				"connection" => be == ["close"],
			)
			
			body = client.read_body(headers, false)
			expect(body.join).to be == "Hello World!"
		end
	end
	
	with "#write_body_and_close" do
		let(:body) {::Protocol::HTTP::Body::Buffered.new(["Hello ", "World!"])}
		
		before do
			server.open!
			client.open!
		end
		
		it "can generate and write response" do
			server.write_body_and_close(body, false)
			server.close
			
			headers = client.read_headers
			expect(headers).to be(:empty?)
			
			body = client.read_body(headers, false)
			expect(body.join).to be == "Hello World!"
		end
		
		with "HEAD request" do
			it "can generate and write response" do
				server.write_body_and_close(body, true)
				server.close
				
				headers = client.read_headers
				expect(headers).to be(:empty?)
				
				body = client.read_response_body("HEAD", 200, headers)
				expect(body).to be_nil
			end
		end
	end
	
	with "#write_body" do
		let(:body) {Protocol::HTTP::Body::Buffered.new}
		
		before do
			server.open!
		end
		
		it "can write empty body" do
			expect(body).to receive(:empty?).and_return(true)
			expect(body).to receive(:length).and_return(false)
			
			expect(server).to receive(:write_empty_body)
			server.write_body("HTTP/1.0", body)
			
			headers = client.read_headers
			expect(headers).to be == [["connection", "keep-alive"], ["content-length", "0"]]
			
			body = client.read_body(headers, false)
			expect(body).to be_nil
		end
		
		it "can write nil body" do
			expect(server).to receive(:write_empty_body)
			server.write_body("HTTP/1.0", nil)
			server.close
			
			headers = client.read_headers
			expect(headers).to be == [["connection", "keep-alive"], ["content-length", "0"]]
			
			body = client.read_body(headers, false)
			expect(body).to be_nil
		end
		
		it "can write fixed length body" do
			expect(body).to receive(:length).and_return(1024)
			expect(server).to receive(:write_fixed_length_body).and_return(true)
			server.write_body("HTTP/1.0", body)
		end
		
		it "can write chunked body" do
			expect(server.persistent).to be == true
			
			expect(body).to receive(:empty?).and_return(false)
			expect(body).to receive(:length).and_return(nil)
			
			expect(server).to receive(:write_chunked_body)
			server.write_body("HTTP/1.1", body)
		end
		
		it "can write fixed length body for HTTP/1.1" do
			expect(body).to receive(:length).and_return(1024)
			expect(server).to receive(:write_fixed_length_body).and_return(true)
			server.write_body("HTTP/1.1", body)
		end
		
		it "can write closed body" do
			expect(server.persistent).to be == true
			
			expect(body).to receive(:empty?).and_return(false)
			expect(body).to receive(:length).and_return(nil)
			
			# Only a response body may be delimited by closing the connection:
			expect(server).to receive(:write_body_and_close)
			server.write_body("HTTP/1.0", body)
		end
		
		it "refuses to write closed body for a request" do
			expect(body).to receive(:empty?).and_return(false)
			expect(body).to receive(:length).and_return(nil)
			expect(body).to receive(:close)
			
			# A request body cannot be delimited by closing the connection, so nothing should be written:
			expect do
				server.write_body("HTTP/1.0", body, false, nil, true)
			end.to raise_exception(Protocol::HTTP1::ProtocolError, message: be =~ /unknown length/)
			
			expect(server).to be(:open?)
			server.close
			expect(client.stream.read).to be == ""
		end
		
		it "can write chunked body for a request" do
			expect(body).to receive(:empty?).and_return(false)
			expect(body).to receive(:length).and_return(nil)
			
			expect(server).to receive(:write_chunked_body)
			server.write_body("HTTP/1.1", body, false, nil, true)
		end
	end
	
	with "bad requests" do
		it "should fail with negative content length" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nContent-Length: -1\r\n\r\nHello World"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::BadRequest)
		end
		
		it "should fail with invalid headers" do
			client.stream.write "GET / HTTP/1.1\r\nHost: \000localhost\r\n\r\nHello World"
			client.stream.close
			
			expect do
				server.read_request
			end.to raise_exception(Protocol::HTTP1::BadHeader)
		end
	end
	
	with "bad responses" do
		it 'should fail if headers contain \r characters' do
			expect do
				server.write_headers(
					[["id", "5\rSet-Cookie: foo-bar"]]
				)
			end.to raise_exception(Protocol::HTTP1::BadHeader)
		end
		
		it 'should fail if headers contain \n characters' do
			expect do
				server.write_headers(
					[["id", "5\nSet-Cookie: foo-bar"]]
				)
			end.to raise_exception(Protocol::HTTP1::BadHeader)
		end
	end
	
	it "enters half-closed (local) state after writing response body" do
		expect(client).to be(:idle?)
		client.write_request("localhost", "GET", "/", "HTTP/1.1", {})
		expect(client).to be(:open?)
		body = Protocol::HTTP::Body::Buffered.new(["Hello World"])
		client.write_body("HTTP/1.1", body)
		expect(client).to be(:half_closed_local?)
		
		expect(server).to be(:idle?)
		request = server.read_request
		server.write_response("HTTP/1.1", 200, {}, nil)
		server.write_body("HTTP/1.1", nil)
		expect(server).to be(:half_closed_local?)
	end
	
	it "returns back to idle state" do
		expect(client).to be(:idle?)
		client.write_request("localhost", "GET", "/", "HTTP/1.1", {})
		expect(client).to be(:open?)
		client.write_body("HTTP/1.1", nil)
		expect(client).to be(:half_closed_local?)
		
		expect(server).to be(:idle?)
		request = server.read_request
		expect(request).to be == ["localhost", "GET", "/", "HTTP/1.1", {}, nil]
		expect(server).to be(:half_closed_remote?)
		
		server.write_response("HTTP/1.1", 200, {}, [])
		server.write_body("HTTP/1.1", nil)
		expect(server).to be(:idle?)
		
		response = client.read_response("GET")
		expect(client).to be(:idle?)
	end
	
	it "transitions to the closed state when using connection: close response body" do
		expect(client).to be(:idle?)
		client.write_request("localhost", "GET", "/", "HTTP/1.0", {})
		expect(client).to be(:open?)
		
		client.write_body("HTTP/1.0", nil)
		expect(client).to be(:half_closed_local?)
		
		expect(server).to be(:idle?)
		request = server.read_request
		expect(server).to be(:half_closed_remote?)
		
		server.write_response("HTTP/1.0", 200, {}, [])
		
		# Length is unknown, and HTTP/1.0 does not support chunked encoding, so this will close the connection:
		body = Protocol::HTTP::Body::Writable.new
		body.write "Hello World"
		body.close_write
		
		server.write_body("HTTP/1.0", body)
		expect(server).not.to be(:persistent)
		expect(server).to be(:closed?)
		
		response = client.read_response("GET")
		body = response.last
		expect(body.join).to be == "Hello World"
		expect(client).to be(:closed?)
	end
	
	with "HTTP/1.0 request body" do
		it "can write a request body of known length" do
			client.write_request("localhost", "POST", "/", "HTTP/1.0", {"connection" => "keep-alive"})
			
			body = Protocol::HTTP::Body::Buffered.new(["Hello World"])
			client.write_body("HTTP/1.0", body, false, nil, true)
			expect(client).to be(:half_closed_local?)
			
			authority, method, path, version, headers, body = server.read_request
			expect(method).to be == "POST"
			expect(body).to be_a(Protocol::HTTP1::Body::Fixed)
			expect(body.join).to be == "Hello World"
			expect(server).to be(:persistent)
		end
		
		it "can write an empty request body of unknown length" do
			client.write_request("localhost", "POST", "/", "HTTP/1.0", {})
			
			body = Protocol::HTTP::Body::Writable.new
			body.close_write
			
			client.write_body("HTTP/1.0", body, false, nil, true)
			expect(client).to be(:half_closed_local?)
			
			authority, method, path, version, headers, body = server.read_request
			expect(body).to be_nil
			expect(server).to be(:persistent)
		end
		
		it "refuses to write a request body of unknown length" do
			client.write_request("localhost", "POST", "/", "HTTP/1.0", {"connection" => "keep-alive"})
			
			# Without a content length, the server would treat these bytes as the start of the next request:
			body = Protocol::HTTP::Body::Writable.new
			body.write "GET /other HTTP/1.1\r\nhost: localhost\r\n\r\n"
			body.close_write
			
			expect do
				client.write_body("HTTP/1.0", body, false, nil, true)
			end.to raise_exception(Protocol::HTTP1::ProtocolError, message: be =~ /unknown length/)
			
			expect(body).to be(:closed?)
			
			# The connection is still open, so the caller is responsible for closing it:
			expect(client).to be(:open?)
			client.close
			
			# Only the request head was written; none of the body bytes reached the server:
			expect(server.stream.read).to be == "POST / HTTP/1.0\r\nhost: localhost\r\nconnection: keep-alive\r\n"
		end
	end
	
	it "raises RefusedError when the stream is broken" do
		client.stream.close
		
		expect do
			client.write_request("localhost", "GET", "/", "HTTP/1.1", {})
		end.to raise_exception(Protocol::HTTP::RefusedError)
	end
	
	it "can't write a request in the closed state" do
		client.state = :closed
		
		expect do
			client.write_request("localhost", "GET", "/", "HTTP/1.0", {})
		end.to raise_exception(Protocol::HTTP::RefusedError)
	end
	
	it "can't read a response in the closed state" do
		client.state = :closed
		
		expect do
			client.read_response("GET")
		end.to raise_exception(Protocol::HTTP1::ProtocolError)
	end
	
	it "can't write a response in the closed state" do
		server.state = :closed
		
		expect do
			server.write_response("HTTP/1.0", 200, {}, nil)
		end.to raise_exception(Protocol::HTTP1::ProtocolError)
	end
	
	it "can't read a request in the closed state" do
		server.state = :closed
		
		expect do
			server.read_request
		end.to raise_exception(Protocol::HTTP1::ProtocolError)
	end
	
	it "can't write response body without writing response" do
		expect do
			server.write_body("HTTP/1.0", nil)
		end.to raise_exception(Protocol::HTTP1::ProtocolError)
	end
	
	it "can't write request body without writing request" do
		expect do
			client.write_body("HTTP/1.0", nil)
		end.to raise_exception(Protocol::HTTP1::ProtocolError)
	end
	
	it "can't read request body without reading request" do
		# Fake empty chunked encoded body:
		client.stream.write("0\r\n\r\n")
		
		body = server.read_request_body("POST", {"transfer-encoding" => ["chunked"]})
		
		expect(body).to be_a(Protocol::HTTP1::Body::Chunked)
		
		expect do
			body.join
		end.to raise_exception(Protocol::HTTP1::ProtocolError)
	end
	
	it "can't write interim response in the closed state" do
		server.state = :closed
		
		expect do
			server.write_interim_response("HTTP/1.0", 100, {})
		end.to raise_exception(Protocol::HTTP1::ProtocolError)
	end
	
	with "#close" do
		it "enters closed state" do
			server.close
			expect(server).to be(:closed?)
		end
		
		it "enters closed state when given an error" do
			expect(server).to be(:persistent)
			error = Protocol::HTTP1::InvalidRequest.new("Invalid request")
			
			expect(server).to receive(:closed).with(error)
			
			server.close(error)
			expect(server).to be(:closed?)
		end
		
		it "can close the body before client is closed" do
			client.open!
			
			# Simulate a CONNECT request, which yields a Body::Remainder:
			server.stream.write("HTTP/1.1 200 Connection Established\r\n\r\n")
			server.stream.close
			
			version, status, reason, headers, body = client.read_response("CONNECT")
			expect(body).to be_a(Protocol::HTTP1::Body::Remainder)
			
			# Close the body before closing the client:
			body.close
			
			# Now, close the client:
			client.close
		end
		
		it "allows closing remainder body after client is closed" do
			client.open!
			
			# Simulate a CONNECT request, which yields a Body::Remainder:
			server.stream.write("HTTP/1.1 200 Connection Established\r\n\r\n")
			server.stream.close
			
			version, status, reason, headers, body = client.read_response("CONNECT")
			expect(body).to be_a(Protocol::HTTP1::Body::Remainder)
			
			# Close the client before reading/closing the body:
			client.close
			
			# Now, close the body, which should not raise:
			body.close
		end
	end
end
