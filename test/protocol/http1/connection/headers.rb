# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2025-2026, by Samuel Williams.

require "protocol/http1/connection"
require "connection_context"

describe Protocol::HTTP1::Connection do
	include_context ConnectionContext
	
	with "#write_response" do
		before do
			server.open!
		end
		
		def validate_headers!(expected_headers = self.headers)
			server.write_empty_body
			client.open!
			
			version, status, reason, headers, body = client.read_response("GET")
			
			expect(headers.to_a).to be == expected_headers.to_a
		end
		
		with "a content-type header" do
			let(:headers) {{"content-type" => "text/plain"}}
			
			it "can parse the header" do
				server.write_response("HTTP/1.1", 200, headers)
				
				validate_headers!
			end
		end
		
		with "an empty header" do
			let(:headers) {{"nothing" => ""}}
			
			it "can parse the header" do
				server.write_response("HTTP/1.1", 200, headers)
				
				validate_headers!
			end
		end
		
		with "a header that contains tab characters" do
			let(:headers) {{"user-agent" => "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_12_4) AppleWebKit/537.36 (KHTML, like Gecko) \t\t\tChrome/55.0.2883.95 Safari/537.36"}}
			
			it "can parse the header" do
				server.write_response("HTTP/1.1", 200, headers)
				
				validate_headers!
			end
		end
		
		with "a header that contains obsolete folding whitespace" do
			let(:headers) {{"user-agent" => "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_12_4) AppleWebKit/537.36 (KHTML, like Gecko)\n\tChrome/55.0.2883.95 Safari/537.36"}}
			
			it "rejects the response" do
				expect do
					server.write_response("HTTP/1.1", 200, headers)
				end.to raise_exception(Protocol::HTTP1::BadHeader)
			end
		end
		
		with "a header that contains invalid characters" do
			let(:headers) {{"user-agent" => "Mozilla\x00Hacker Browser"}}
			
			it "rejects the response" do
				expect do
					server.write_response("HTTP/1.1", 200, headers)
				end.to raise_exception(Protocol::HTTP1::BadHeader)
			end
		end
		
		with "a header that contains invalid high characters" do
			let(:headers) {{"user-agent" => "Mozilla\x7FHacker Browser"}}
			
			it "allows the response" do
				server.write_response("HTTP/1.1", 200, headers)
				
				validate_headers!
			end
		end
	end
	
	with "#read_request" do
		let(:headers) {Array.new}
		
		before do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\n#{headers.join("\r\n")}\r\n\r\n"
			client.stream.close
		end
		
		with "a header that contains tab characters" do
			let(:headers) {[
				"user-agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10_12_4) AppleWebKit/537.36 (KHTML, like Gecko) \t\t\tChrome/55.0.2883.95 Safari/537.36"
			]}
			
			it "can parse the header" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"user-agent" => be == "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_12_4) AppleWebKit/537.36 (KHTML, like Gecko) \t\t\tChrome/55.0.2883.95 Safari/537.36"
				)
			end
		end
		
		with "a header that contains obsolete folding whitespace" do
			let(:headers) {[
				"user-agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10_12_4) AppleWebKit/537.36 (KHTML, like Gecko)\n\tChrome/55.0.2883.95 Safari/537.36"
			]}
			
			it "rejects the request" do
				expect do
					server.read_request
				end.to raise_exception(Protocol::HTTP1::BadHeader)
			end
		end
		
		with "a header that contains invalid characters" do
			let(:headers) {[
				"user-agent: Mozilla\x00Hacker Browser"
			]}
			
			it "rejects the request" do
				expect do
					server.read_request
				end.to raise_exception(Protocol::HTTP1::BadHeader)
			end
		end
		
		with "a header that contains invalid high characters" do
			let(:headers) {[
				"user-agent: Mozilla\x7FHacker Browser"
			]}
			
			it "allows the request" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"user-agent" => be == "Mozilla\x7FHacker Browser"
				)
			end
		end
		
		with "a header that contains null character" do
			let(:headers) {[
				"user-agent: Mozilla\x00Hacker Browser"
			]}
			
			it "rejects the request" do
				expect do
					server.read_request
				end.to raise_exception(Protocol::HTTP1::BadHeader)
			end
		end
		
		with "a header that has empty value but includes optional whitespace" do
			let(:headers) {[
				"user-agent: "
			]}
			
			it "can parse the header" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"user-agent" => be == ""
				)
			end
		end
		
		with "a header that has empty value" do
			let(:headers) {[
				"user-agent:"
			]}
			
			it "can parse the header" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"user-agent" => be == ""
				)
			end
		end
		
		with "a header that has invalid name" do
			let(:headers) {[
				"invalid name: value"
			]}
			
			it "rejects the request" do
				expect do
					server.read_request
				end.to raise_exception(Protocol::HTTP1::BadHeader)
			end
		end
		
		with "a header that has empty name" do
			let(:headers) {[
				": value"
			]}
			
			it "rejects the request" do
				expect do
					server.read_request
				end.to raise_exception(Protocol::HTTP1::BadHeader)
			end
		end
		
		with "a header with leading whitespace (spaces)" do
			let(:headers) {[
				"x-test:   here it is"
			]}
			
			it "strips leading spaces" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"x-test" => be == ["here it is"]
				)
			end
		end
		
		with "a header with leading whitespace (tabs)" do
			let(:headers) {[
				"x-test:\t\there it is"
			]}
			
			it "strips leading tabs" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"x-test" => be == ["here it is"]
				)
			end
		end
		
		with "a header with leading whitespace (mixed)" do
			let(:headers) {[
				"x-test: \t \there it is"
			]}
			
			it "strips leading spaces and tabs" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"x-test" => be == ["here it is"]
				)
			end
		end
		
		with "a header with trailing whitespace (spaces)" do
			let(:headers) {[
				"x-test: here it is   "
			]}
			
			it "strips trailing spaces" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"x-test" => be == ["here it is"]
				)
			end
		end
		
		with "a header with trailing whitespace (tabs)" do
			let(:headers) {[
				"x-test: here it is\t\t"
			]}
			
			it "strips trailing tabs" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"x-test" => be == ["here it is"]
				)
			end
		end
		
		with "a header with trailing whitespace (mixed)" do
			let(:headers) {[
				"x-test: here it is \t \t"
			]}
			
			it "strips trailing spaces and tabs" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"x-test" => be == ["here it is"]
				)
			end
		end
		
		with "a header with both leading and trailing whitespace" do
			let(:headers) {[
				"x-test: \t here it is \t "
			]}
			
			it "strips both leading and trailing whitespace" do
				authority, method, target, version, headers, body = server.read_request
				
				expect(headers).to have_keys(
					"x-test" => be == ["here it is"]
				)
			end
		end
		
		["\v", "\f"].each do |character|
			with "a header with a trailing #{character.inspect}", unique: character.inspect do
				let(:headers) {[
					"x-test: here it is#{character}"
				]}
				
				it "preserves it, since it is not optional whitespace" do
					authority, method, target, version, headers, body = server.read_request
					
					expect(headers).to have_keys(
						"x-test" => be == ["here it is#{character}"]
					)
				end
			end
			
			with "a transfer-encoding with a trailing #{character.inspect}", unique: "transfer-encoding #{character.inspect}" do
				let(:headers) {[
					"transfer-encoding: chunked#{character}"
				]}
				
				it "does not read it as chunked" do
					expect do
						server.read_request
					end.to raise_exception(Protocol::HTTP1::BadRequest)
				end
			end
		end
	end
	
	with "trailing whitespace in framing headers" do
		it "reads a chunked body and leaves a pipelined request on the connection" do
			client.stream.write "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked \t\r\n\r\n5\r\nHello\r\n0\r\n\r\nGET /second HTTP/1.1\r\nHost: localhost\r\n\r\n"
			client.stream.close
			
			authority, method, target, version, headers, body = server.read_request
			
			expect(body.join).to be == "Hello"
			expect(server).to be(:persistent)
			expect(server.read_line).to be == "GET /second HTTP/1.1"
		end
		
		it "honours connection: close" do
			client.stream.write "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close \r\n\r\n"
			client.stream.close
			
			server.read_request
			
			expect(server.persistent).to be == false
		end
	end
end
