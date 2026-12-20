# Changelog

All notable changes to this package are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the package uses [Semantic Versioning](https://semver.org/).

## [0.1.0] - 2026-12-20

### Added

- `WebSocket`, the sans-IO connection (tungstenite's `WebSocketContext`): `feed(_:)`, `read()`, `send(_:)`, `close(_:)`, `write(into:maxBytes:)` and `receivedEOF()`, with automatic pongs and close replies.
- `WebSocketConfig` with `maxMessageSize` (64 MiB), `maxFrameSize` (16 MiB) and `acceptUnmaskedFrames`.
- `Message`, `CloseFrame`, `CloseCode`, `Frame`, `FrameHeader`, `OpCode`, `FrameCodec` (tungstenite's `FrameSocket`) and `applyMask(_:_:)`.
- The opening handshake on swift-http types: `ServerHandshake` (`parseRequest`, `response(for:)`, `writeResponse`, `accept`), `ClientHandshake` (`generateKey`, `generateRequest`, `parseResponse`, `verify`), `ClientRequestBuilder`, `clientRequest(_:)`, `uriMode(_:)`, `deriveAcceptKey(_:)` and `parseHeaders(_:)`.
- `WebSocketError`, a non-frozen error enum.
