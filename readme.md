# Protocol::HTTP1

Provides a low-level implementation of the HTTP/1 protocol.

[![Development Status](https://github.com/socketry/protocol-http1/workflows/Test/badge.svg)](https://github.com/socketry/protocol-http1/actions?workflow=Test)

## Installation

Add this line to your application's Gemfile:

``` ruby
gem "protocol-http1"
```

And then execute:

    $ bundle

Or install it yourself as:

    $ gem install protocol-http1

## Usage

Please see the [project documentation](https://socketry.github.io/protocol-http1/) for more details.

  - [Getting Started](https://socketry.github.io/protocol-http1/guides/getting-started/index) - This guide explains how to get started with `protocol-http1`, a low-level implementation of the HTTP/1 protocol for building HTTP clients and servers.

  - [Message Limits](https://socketry.github.io/protocol-http1/guides/message-limits/index) - This guide explains the limits that bound how much of an HTTP/1 message `protocol-http1` buffers before handing it to the application, and how to configure them.

## Releases

Please see the [project releases](https://socketry.github.io/protocol-http1/releases/index) for all releases.

### v0.43.1

  - A connection is no longer persistent if a request or response body was not completely written, e.g. because the body failed or the task was stopped. Previously, the connection could be reused, and the remote end would read the next message as part of the incomplete body.
  - Reject chunk extensions containing a bare CR, LF or NUL with `BadRequest`, rather than ignoring them. A proxy could treat a bare LF as the end of the line, and disagree about where the request ends, which could allow request smuggling.

### v0.43.0

  - `Protocol::HTTP1::Connection#write_interim_response` accepts `nil` (or omitted) headers. Previously it raised `NoMethodError` after writing the status line, leaving a partial response on the connection.
  - `Protocol::HTTP1::Connection#write_interim_response` writes nothing for an HTTP/1.0 version, as a server must not send a 1xx response to an HTTP/1.0 client (RFC 9110 Section 15.2). The state is still checked.

### v0.42.0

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

### v0.41.0

  - Map remote socket failures to `Protocol::HTTP::RemoteError` and prevent connection reuse.

### v0.40.2

  - Handle unexpected EOF while reading chunked trailers.

### v0.40.1

  - Bound fixed-length and chunked body reads, and validate chunk terminators.

### v0.40.0

  - Use `Protocol::HTTP::Status` for standard HTTP status descriptions and remove the duplicate `Protocol::HTTP1::Reason` table.

### v0.39.0

  - Rename `RequestRefusedError` -\> `RefusedError`.

### v0.38.0

  - `write_request` now raises `Protocol::HTTP::RequestRefusedError` if the request line or headers cannot be written, indicating the request was not processed and can be safely retried.

### v0.37.1

  - Defer `body.close` in `write_chunked_body`, `write_fixed_length_body`, and `write_body_and_close` until after the response is fully written and flushed. Previously, `body.each` called `close` in its `ensure` block before the terminal chunk (chunked encoding) or final flush was written, causing `rack.response_finished` callbacks to delay the client-visible response completion.

## Contributing

We welcome contributions to this project.

1.  Fork it.
2.  Create your feature branch (`git checkout -b my-new-feature`).
3.  Commit your changes (`git commit -am 'Add some feature'`).
4.  Push to the branch (`git push origin my-new-feature`).
5.  Create new Pull Request.

### Running Tests

To run the test suite:

``` shell
bundle exec sus
```

### Making Releases

To prepare a release branch and open a pull request from an up-to-date `main`:

``` shell
bundle exec bake gem:github:release:patch # or minor or major
```

See [bake-gem-github](https://github.com/socketry/bake-gem-github) for setup, remote releases, and recovery.

### Developer Certificate of Origin

In order to protect users of this project, we require all contributors to comply with the [Developer Certificate of Origin](https://developercertificate.org/). This ensures that all contributions are properly licensed and attributed.

### Community Guidelines

This project is best served by a collaborative and respectful environment. Treat each other professionally, respect differing viewpoints, and engage constructively. Harassment, discrimination, or harmful behavior is not tolerated. Communicate clearly, listen actively, and support one another. If any issues arise, please inform the project maintainers.
