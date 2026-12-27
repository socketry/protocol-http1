# Releases

## Unreleased

  - Add `Protocol::HTTP1::Connection#write_error`, the error which caused writing to the stream to fail, if any. Once writing fails, what the remote peer already sent can still be read, e.g. a response which a server sent before it closed the connection. An error raised by the body being written is not recorded, so a client can tell the two apart.
  - A connection is no longer persistent once writing to the stream fails. Previously, if writing an empty body failed after the response had been read, the connection returned to the idle state and could be reused.
  - End the output of a connection after writing a body, even if closing the body fails or is interrupted, e.g. because the task writing it is stopped. Previously, the connection stayed in the open (or half-closed remote) state.

## v0.43.1

  - A connection is no longer persistent if a request or response body was not completely written, e.g. because the body failed or the task was stopped. Previously, the connection could be reused, and the remote end would read the next message as part of the incomplete body.
  - Reject chunk extensions containing a bare CR, LF or NUL with `BadRequest`, rather than ignoring them. A proxy could treat a bare LF as the end of the line, and disagree about where the request ends, which could allow request smuggling.

## v0.43.0

  - `Protocol::HTTP1::Connection#write_interim_response` accepts `nil` (or omitted) headers. Previously it raised `NoMethodError` after writing the status line, leaving a partial response on the connection.
  - `Protocol::HTTP1::Connection#write_interim_response` writes nothing for an HTTP/1.0 version, as a server must not send a 1xx response to an HTTP/1.0 client (RFC 9110 Section 15.2). The state is still checked.

## v0.42.0

  - `Protocol::HTTP1::Connection#write_body` accepts a trailing `request` argument. When true, an HTTP/1.0 body of unknown length raises `ProtocolError` instead of being written close-delimited, which the server would read as the next request. Clients should pass it when writing request bodies.
  - Reject `transfer-encoding` in HTTP/1.0 messages and requests whose final transfer coding is not `chunked` with `BadRequest`, and mark the connection as non-persistent, as required by RFC 9112 for reliable message framing.
  - Reject requests whose `transfer-encoding` is anything other than exactly `chunked` (e.g. `gzip, chunked`), since no other transfer coding is decoded and the application would otherwise receive a still-encoded body. Reject any message that applies `chunked` more than once, including across multiple `transfer-encoding` headers.
  - Only accept `HTTP/1.x` versions (case-sensitive) in request lines (`InvalidRequest`) and response status lines (`BadRequest`). Previously versions such as `HTTP/2.0`, `HTTP/0.9`, `HTTP/1x1` or `http/1.1` were accepted and treated as HTTP/1.1.
  - Ignore the `upgrade` header in HTTP/1.0 requests, as required by RFC 9110 Section 7.8, so the request body is framed by the remaining headers rather than being read until the connection is closed.
  - `Protocol::HTTP1::Connection#read_body` takes `request` instead of `remainder` as its second argument, matching `write_body`. It defaults to `true`, so `read_body(headers)` keeps request framing and never reads until the connection is closed. Callers passing `true` to read a response body should now pass `false`.
  - `Protocol::HTTP1::Connection#read_request_body` and `#read_response_body` take the message `version` as an additional argument. Subclasses overriding them must accept it.
  - Strip trailing optional whitespace (space and horizontal tab) from received header and chunked trailer field values, so that values such as ` transfer-encoding: chunked  ` and ` connection: close  ` are interpreted correctly. Other characters, such as vertical tab and form feed, are preserved. Header and trailer sections are now parsed by `Protocol::HTTP1::Connection#read_field`.
  - Limit the number of fields in a header or trailer section with the `field_count_limit:` connection option, defaulting to `DEFAULT_FIELD_COUNT_LIMIT` (1024). Exceeding it raises `Protocol::HTTP1::FieldCountError`, a `BadRequest`. Previously a peer could send an unlimited number of fields.
  - Limit every line to `line_length_limit` bytes (`DEFAULT_LINE_LENGTH_LIMIT`, 8 KiB, including the CRLF), and every message head and trailer section to `head_size_limit` bytes (`DEFAULT_HEAD_SIZE_LIMIT`, 32 KiB), alongside `field_count_limit`. Exceeding the head size raises `Protocol::HTTP1::HeadSizeError`. See the message limits guide; these limits are shared with base-http.
  - `Protocol::HTTP1::LineLengthError` is now a `BadRequest`, so a server responds `400 Bad Request` to an overlong line rather than closing the connection without a response.
  - `maximum_line_length:` and `DEFAULT_MAXIMUM_LINE_LENGTH` are deprecated in favour of `line_length_limit:` and `DEFAULT_LINE_LENGTH_LIMIT`.
  - `Protocol::HTTP1::Connection#read_trailer_fields` reads a trailer section within the limits, and is used by `Protocol::HTTP1::Body::Chunked`.

## v0.41.0

  - Map remote socket failures to `Protocol::HTTP::RemoteError` and prevent connection reuse.

## v0.40.2

  - Handle unexpected EOF while reading chunked trailers.

## v0.40.1

  - Bound fixed-length and chunked body reads, and validate chunk terminators.

## v0.40.0

  - Use `Protocol::HTTP::Status` for standard HTTP status descriptions and remove the duplicate `Protocol::HTTP1::Reason` table.

## v0.39.0

  - Rename `RequestRefusedError` -\> `RefusedError`.

## v0.38.0

  - `write_request` now raises `Protocol::HTTP::RequestRefusedError` if the request line or headers cannot be written, indicating the request was not processed and can be safely retried.

## v0.37.1

  - Defer `body.close` in `write_chunked_body`, `write_fixed_length_body`, and `write_body_and_close` until after the response is fully written and flushed. Previously, `body.each` called `close` in its `ensure` block before the terminal chunk (chunked encoding) or final flush was written, causing `rack.response_finished` callbacks to delay the client-visible response completion.

## v0.37.0

  - `Protocol::HTTP1::BadRequest` now includes `Protocol::HTTP::BadRequest` for better interoperability and handling of bad request errors across different HTTP protocol implementations.

## v0.36.0

  - Indicate trailers from chunked body for better validation by `Protocol::HTTP::Headers`.

## v0.35.2

  - Tidy up implementation of `read_line?` to handle line length errors and protocol violations more clearly.
  - Improve error handling for unexpected connection closures (`Errno::ECONNRESET`) in `read_line?`.

## v0.35.0

  - Add traces provider for `Protocol::HTTP1::Connection`.

## v0.34.1

  - Fix connection state handling to allow idempotent response body closing.
  - Add `kisaten` fuzzing integration for improved security testing.

## v0.34.0

  - Support empty header values in HTTP parsing for better compatibility.

## v0.33.0

  - Support high-byte characters in HTTP headers for improved international compatibility.

## v0.32.0

  - Fix header parsing to handle tab characters between values correctly.
  - Complete documentation coverage for all public APIs.

## v0.31.0

  - Enforce one-way transition for persistent connections to prevent invalid state changes.

## v0.30.0

  - Make `authority` header optional in HTTP requests for improved flexibility.

## v0.29.0

  - Add block/yield interface to `read_request` and `read_response` methods.

## v0.28.1

  - Fix handling of `nil` lines in HTTP parsing.

## v0.28.0

  - Add configurable maximum line length to prevent denial of service attacks.

## v0.27.0

  - Improve error message clarity and debugging information.
  - Separate state machine logic from connection callbacks for better architecture.

## v0.26.0

  - Improve error handling propagation through connection closure.

## v0.25.0

  - Fix connection stream handling when closing response bodies.
  - Improve connection state management for better reliability.

## v0.24.0

  - Add connection state tracking for safer connection reuse.

## v0.23.0

  - Add `Body#discard` method support for improved resource management.

## v0.22.0

  - Improve handling of underlying stream objects for better stability.

## v0.21.0

  - Fix connection persistence handling for `1xx` responses and remainder bodies.
  - Improve debug output readability by using `.inspect` instead of `.dump`.
  - Enhanced request upgrade body handling.

## v0.20.0

  - Restructure error hierarchy for better error handling consistency.

## v0.19.1

  - Fix stream flushing in `write_body_and_close` for proper connection cleanup.

## v0.19.0

  - Add `#hijacked?` method to check connection hijack status.

## v0.18.0

  - Add persistent connection handling examples.
  - Improve performance by avoiding blocking operations on `eof?` checks.

## v0.17.0

  - Add `HTTP/1` client and server example implementations.

## v0.16.1

  - Allow external control of persistent connection settings.
  - Separate request line and response status line parsing for better maintainability.

## v0.16.0

  - Add support for HTTP interim (informational) responses like `103 Early Hints`.
  - Improve error messages by including `content_length` in debugging output.

## v0.15.1

  - Add strict validation for `content-length` and chunk length values.

## v0.15.0

  - Migrate test suite to `Sus` testing framework with 100% coverage.

## v0.14.6

  - Handle `IOError` for closed streams gracefully.
  - Improve memory management by removing string ownership model.
  - Add early hints server example.

## v0.14.4

  - Improve trailer handling when content length is known in advance.

## v0.14.3

  - Enhanced trailer support with comprehensive test coverage.

## v0.14.2

  - Prefer chunked transfer encoding when possible for better streaming performance.

## v0.14.1

  - Improve error handling when reading chunk length lines.

## v0.14.0

  - Rename "trailers" to "trailer" for HTTP specification compliance.

## v0.13.2

  - Enable `HTTP/1.1` connections to write fixed-length message bodies.

## v0.13.1

  - Fix `HTTP/1` request parsing example in documentation.

## v0.13.0

  - Implement pessimistic flushing strategy for better performance.
  - Add fuzzing infrastructure for security testing.

## v0.12.0

  - Update dependencies to latest compatible versions.

## v0.11.1

  - Improve header and trailer processing logic.
  - Update behavior to match new `write_body` semantics.

## v0.11.0

  - Add comprehensive HTTP trailer support for chunked transfers.
  - Simplify chunked encoding implementation.

## v0.10.3

  - Improve handling of `HEAD` requests and responses.
  - Better error handling for incomplete fixed-length message bodies.

## v0.10.2

  - Add RFC-compliant header validation during read and write operations.
  - Improve performance with `frozen_string_literals: true`.

## v0.10.1

  - Drop support for Ruby 2.3 (end of life).
  - Validate that response header values don't contain `CR` or `LF` characters.

## v0.10.0

  - Parse HTTP `connection` header values as case-insensitive per RFC specification.

## v0.9.0

  - Enhanced `Remainder` body implementation with comprehensive test coverage.
  - Improve HTTP `CONNECT` method handling for both client and server.
  - Improve performance by removing array allocation in method arguments.

## v0.8.3

  - Restore Ruby 2.3 compatibility using monkey patches.
  - Enhanced test suite with improved memory and file handling utilities.

## v0.8.2

  - Simplify HTTP request line validation logic.

## v0.8.1

  - Improve error handling and recovery for malformed HTTP requests.

## v0.8.0

  - Add automatic HTTP reason phrase generation based on status codes.

## v0.7.0

  - Enhanced connection hijacking support for pooled connections.

## v0.6.0

  - Adopt `Protocol::HTTP` Body abstractions for better consistency.
  - Require callers to handle hijacking for `HTTP/1` protocol upgrades.
  - Add flexible request/response body and upgrade handling.
  - Fix WebSocket compatibility issues with Safari browser.

## v0.5.0

  - Return `nil` when unable to read HTTP request line (connection closed).

## v0.4.1

  - Ensure output streams are properly closed within accept blocks.

## v0.4.0

  - Improve handling of HTTP upgrade request and response message bodies.

## v0.3.0

  - Enhanced support for partial connection hijacking and protocol upgrades.

## v0.2.0

  - Improve error handling throughout the codebase.

## v0.1.0

  - Initial public release of `Protocol::HTTP1`.
  - Low-level `HTTP/1.0` and `HTTP/1.1` protocol implementation.
  - Support for persistent connections, chunked transfer encoding, and connection upgrades.
