# Changelog

All notable changes to this package are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the package uses [Semantic Versioning](https://semver.org/).

## [0.2.0] - 2026-12-20

### Added

- permessage-deflate (RFC 7692), ported from `ratchet_deflate` 1.2.1 (RFC-0052):
  - `DeflateConfig` (with `offer`), `NegotiatedDeflate`, and `PerMessageDeflate.negotiateServer` and `negotiateClient`.
  - `ServerHandshake.response(for:compression:)`, and `WebSocket(role:config:deflate:)` with `negotiatedDeflate`.
  - Text and binary messages are sent compressed with RSV1 when it is on. Compressed messages are decompressed whole, with `maxMessageSize` applied to the decompressed size.
- `WebSocketError.compression(_:)` and `.extensionNegotiation(_:)`.

### Changed

- Depends on swift-deflate 0.7 and swift-bytes 1.0.
- RSV1 is still an error without the extension, and always an error on control and continuation frames.

## [0.1.0] - 2026-12-20

### Added

- `WebSocket`, the sans-IO connection (tungstenite's `WebSocketContext`): `feed(_:)`, `read()`, `send(_:)`, `close(_:)`, `write(into:maxBytes:)` and `receivedEOF()`, with automatic pongs and close replies.
- `WebSocketConfig` with `maxMessageSize` (64 MiB), `maxFrameSize` (16 MiB) and `acceptUnmaskedFrames`.
- `Message`, `CloseFrame`, `CloseCode`, `Frame`, `FrameHeader`, `OpCode`, `FrameCodec` (tungstenite's `FrameSocket`) and `applyMask(_:_:)`.
- The opening handshake on swift-http types: `ServerHandshake` (`parseRequest`, `response(for:)`, `writeResponse`, `accept`), `ClientHandshake` (`generateKey`, `generateRequest`, `parseResponse`, `verify`), `ClientRequestBuilder`, `clientRequest(_:)`, `uriMode(_:)`, `deriveAcceptKey(_:)` and `parseHeaders(_:)`.
- `WebSocketError`, a non-frozen error enum.
