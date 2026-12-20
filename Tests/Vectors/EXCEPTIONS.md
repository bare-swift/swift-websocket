# Test-parity exceptions

Per [RFC-0002](https://github.com/bare-swift/bare-swift/blob/main/rfcs/0002-test-parity-policy.md), this file records how the tests differ from upstream.

## Source: `tungstenite` 0.30.0

### Unit tests in `src/` (49)

Ported (43 of 49, two of them as one test, so 42 tests), in `UpstreamTests.swift`, one suite per module: `coding.rs` (4), `frame.rs` (4), `mask.rs` (1), `frame/mod.rs` (6), `protocol/mod.rs` (3), `message.rs` (5 of 6), `handshake/mod.rs` (1), `handshake/headers.rs` (3), `handshake/server.rs` (7), `handshake/client.rs` (8).

Differences:
- **`FrameSocket` is `FrameCodec`.** Upstream reads frames from a `Read` stream; the port feeds bytes in. `read_frames` checks the leftover bytes with `remaining` instead of `into_inner`.
- **`format` and `format_into_buf`** are one function here, `format(into:)`, which appends to an array. Both tests call it.
- **`binary_convert_bytes` and `binary_convert_vec`** differ only in the Rust input type (`Bytes`, `Vec<u8>`). Both are `[UInt8]` here, so they are one test, `binaryConvertVec`.
- **`length_above_usize_max_rejected`** runs only on 32-bit targets upstream. The port rejects a length above `Int.max` on every target, and the test always runs.
- **`test_apply_mask`** compares the word-at-a-time mask with the byte-at-a-time fallback, as upstream; the port's fast path loads unaligned 32-bit words.
- **`receive_messages`, `size_limiting_*`** feed bytes instead of reading from a `Cursor` wrapped in a mock writer.
- **The client handshake tests** build requests with `clientRequest(_:)` (`IntoClientRequest for &str`). `invalid_custom_request` uses a `RequestHead` with no URI path and no headers.

Not ported (6):
- **`error.rs`: `error_size`, `tls_error_size`, `protocol_error_size`** check Rust memory layout.
- **`utf8.rs`: `hash_consistency`** checks that `Utf8Bytes` hashes like `str`. Text is a Swift `String` here (RFC-0051 unresolved question 1), so there is no wrapper type.
- **`buffer.rs`: `simple_reading`, `reading_in_chunks`** test `ReadBuffer`, a read buffer over a stream. Sans-IO has no stream; the caller owns reads.
- **`handshake/machine.rs`** (no tests upstream) reads and writes the handshake over a stream and is not ported. `ServerHandshake.accept` keeps its one rule, that bytes after the request are an error.
- **`client.rs` connectors** (TCP, TLS, the `url` crate) have no unit tests and are out of scope (RFC-0051 D6).

### Repository `tests/` (6)

All ported in `ConnectionTests.swift`, over an in-memory client/server pair joined by a real handshake instead of TCP sockets. A socket closing becomes `receivedEOF()`.

- **`connection_reset.rs`** (3): `serverClose`, `evilServerClose`, `clientClose`. In `test_evil_server_close` the server drops the socket with a TCP reset; sans-IO a reset and an end of stream are the same call, so the test checks that it is reported as a normal close after the handshake.
- **`no_send_after_close.rs`**, **`receive_after_init_close.rs`**: as upstream.
- **`write.rs`: `write_flush_behaviour`** counts `write` and `flush` calls against a write buffer size. There is no write buffer size or flush sans-IO; the port checks that the same messages produce the same bytes (10 + 100 × 11).

## Added tests

`AddedTests.swift` (RFC-0051 W3 and rules upstream tests only through Autobahn):

- Frames fed one byte at a time, and split at every offset, give the same messages.
- `write(into:maxBytes:)` resumed every 7 bytes across a 5000-byte frame.
- A ping inside a fragmented message is returned and answered; only the latest pong is kept queued.
- Invalid UTF-8 fails at the fragment that contains it, an unfinished sequence at the end fails, and a surrogate in one frame fails; a `€` split across fragments succeeds.
- The frame limit at and over (enforced from the header alone) and the message limit at the limit.
- Protocol violations: unmasked frame to a server (and `acceptUnmaskedFrames`), masked frame to a client, oversized and fragmented control frames, reserved bits, stray continuation, a new message inside a fragmented one, reserved opcodes, a one-byte close payload.
- A disallowed close code (1005) is answered with 1002 "Protocol violation".
- End of stream without a close handshake; client frames are masked; every length encoding round-trips.
- Handshake rules: junk after the request, a wrong accept key, a non-101 response, subprotocol negotiation, scheme/method/version checks, and the exact 101 bytes for the RFC 6455 example.

## Source: `ratchet_deflate` 1.2.1 (permessage-deflate, RFC-0052)

### Tests in `src/tests.rs` (17)

All 17 are ported, in `DeflateTests.swift` (`RatchetDeflateTests`), with the same inputs and expected values. Upstream checks the error's text for two of them. Here those are `WebSocketError.extensionNegotiation` with the same message.

Differences from the crate:
- **The server echoes `server_max_window_bits`.** The crate accepts an offer with `server_max_window_bits=N` but leaves it out of its answer. RFC 7692 § 7.1.2.1 says the server accepts the parameter by including it, so the port includes it. No upstream test covers it; `serverEchoesAcceptedServerMaxWindowBits` does.
- **Window bits 8 are honoured.** The crate raises 8 to 9 for zlib, which cannot compress with a 256-byte window. swift-deflate can, so it uses 256 bytes as agreed.
- **The encoder never uses context takeover.** swift-deflate's encoder does not match across messages, so `compressReset` needs no action. RFC 7692 allows this for either setting.
- **`ratchet_ext`'s extension traits** (`ExtensionProvider`, split and reunite) are not ported. The negotiation functions and the connection take `DeflateConfig` and `NegotiatedDeflate` directly.
- **`WebSocketConfig.compression`** from RFC-0052 D2 is not added: the negotiated value goes to `WebSocket(role:config:deflate:)`, so a config field would be a second place to say the same thing.

Added (13, `DeflateAddedTests`):
- a compressed round trip both ways, with RSV1 on the wire;
- 50 messages with context takeover;
- an empty message sent uncompressed;
- zlib vectors with context takeover, which fail to decode after a reset;
- a fragmented compressed message with a ping between its fragments;
- RSV1 on a control frame, on a continuation frame, and without negotiation;
- the decompressed size limit, at the limit and over it;
- invalid UTF-8 inside compressed text;
- the `server_max_window_bits` echo;
- an 8-bit window;
- no offer means no extension.
