# Message Limits

This guide explains the limits that bound how much of an HTTP/1 message `protocol-http1` buffers before handing it to the application, and how to configure them.

## Overview

Without limits, a peer could make a connection buffer an unbounded request or response head: one enormous line, or an endless stream of short field lines. `protocol-http1` applies three limits to every message it reads. They are shared with `base-http`, so both libraries accept and reject the same inputs.

| Limit | Measures | Applies to | Default |
|---|---|---|---|
| `line_length_limit` | Bytes in one line, including its CRLF | Every line: the request or status line, field lines, the empty line ending a section, and chunk lines | 8,192 (8 KiB) |
| `head_size_limit` | Bytes in a head or trailer section, including every CRLF | Each message head, and each trailer section, measured separately | 32,768 (32 KiB) |
| `field_count_limit` | Field lines in one section | Each header section, and each trailer section, counted separately | 1,024 |

Body data is not limited here. It is framed by `content-length` or chunk sizes, and should be limited by the application.

## Configuration

Each limit is a keyword argument to {ruby Protocol::HTTP1::Connection#initialize}, and is available as an attribute:

``` ruby
connection = Protocol::HTTP1::Connection.new(stream,
	line_length_limit: 16 * 1024,
	head_size_limit: 64 * 1024,
	field_count_limit: 256,
)

connection.head_size_limit # => 65536
```

The defaults are {ruby Protocol::HTTP1::DEFAULT_LINE_LENGTH_LIMIT}, {ruby Protocol::HTTP1::DEFAULT_HEAD_SIZE_LIMIT} and {ruby Protocol::HTTP1::DEFAULT_FIELD_COUNT_LIMIT}.

Every limit must be a positive integer. There is no value that disables a limit: unbounded parsing is the problem these limits prevent, and a large value makes the choice explicit.

`maximum_line_length:` is a deprecated alias for `line_length_limit:`.

## Definitions

- A **line** is a sequence of bytes terminated by CRLF. Its length includes the CRLF.
- A **head** is the request or status line, every header field line, and the empty line that ends the header section.
- A **trailer section** is every field line after the last chunk (`0\r\n`) of a chunked body, and the empty line that ends it. It does not include the last chunk line.
- A **chunk line** is the line before each chunk: the chunk size in hexadecimal, optional `;extensions`, and CRLF.

### Boundaries

Every limit is inclusive. A value equal to the limit is accepted, and one more is rejected:

- A line of exactly `line_length_limit` bytes, including its CRLF, is accepted.
- A head or trailer section of exactly `head_size_limit` bytes is accepted.
- A section with exactly `field_count_limit` field lines is accepted.

### What counts

- `head_size_limit` counts the request or status line, every header field line, and the terminating empty line. A trailer section is measured from its first field line, and does not use up the head's budget.
- `field_count_limit` counts every field line, including `host`, `content-length`, `transfer-encoding` and `connection`, once per line. Header and trailer fields are counted separately.
- Each message on a persistent connection is limited separately.
- Responses are limited in the same way as requests, so the limits also protect clients.

### Detection

A line is rejected as soon as `line_length_limit` bytes are buffered without a CRLF, and a section as soon as `head_size_limit` bytes are buffered without its terminating empty line, without waiting for more input. When an input exceeds more than one limit, any of the corresponding errors may be raised.

## Errors

| Error | Raised when |
|---|---|
| {ruby Protocol::HTTP1::LineLengthError} | A line is longer than `line_length_limit`. |
| {ruby Protocol::HTTP1::HeadSizeError} | A head or trailer section is larger than `head_size_limit`. |
| {ruby Protocol::HTTP1::FieldCountError} | A section has more field lines than `field_count_limit`. |

Each is a {ruby Protocol::HTTP1::BadRequest}. A server such as `async-http` responds to a request that exceeds a limit with `400 Bad Request`, and closes the connection. A client fails the request and does not reuse the connection. Error messages never include received bytes.

## Choosing Limits

- **8 KiB lines** match nginx's 8 KiB header buffers, and allow long cookies and `authorization` headers.
- **32 KiB heads** match nginx's default of four 8 KiB buffers. Puma allows 112 KiB, so an application moving from Puma with very large cookies may need a larger `head_size_limit`.
- **1,024 fields** is far above anything legitimate, and counting fields is cheap. It bounds the per-field work that `head_size_limit` alone would not, since 32 KiB of tiny fields could hold thousands of them.
