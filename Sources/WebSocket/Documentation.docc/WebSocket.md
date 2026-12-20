# ``WebSocket``

The WebSocket protocol (RFC 6455) without I/O, translated from the Rust `tungstenite` crate.

## Overview

This package parses and writes frames, assembles messages, answers pings, runs the close
handshake and performs the opening handshake on swift-http types. It never touches a
socket: you feed it the bytes you read and write out the bytes it produces, the same
sans-IO style as swift-http1.

A server, after reading a request head:

```swift
import WebSocket

guard let (_, response) = try ServerHandshake.accept(requestBytes[...]) else { return }  // need more bytes
// write `response` to the socket

var ws = WebSocket(role: .server)
ws.feed(bytesFromSocket)
while let message = try ws.read() {
    if case .text(let text) = message { try ws.send(.text(text)) }   // echo
}
var output: [UInt8] = []
ws.write(into: &output)    // replies, pongs and close frames
```

A client:

```swift
let handshake = try ClientHandshake(request: try clientRequest("ws://localhost:8080/chat"))
// write handshake.request, then read until the response head is complete:
if let (consumed, response) = try ClientHandshake.parseResponse(input[...]) {
    try handshake.verify(response)
    var ws = WebSocket(partiallyRead: input[consumed...], role: .client)
    try ws.send(.text("hello"))
}
```

When ``WebSocket/read()`` or ``WebSocket/send(_:)`` throws
``WebSocketError/connectionClosed``, the close handshake is done: write out any pending
output and close the socket. When the socket reaches end of stream, call
``WebSocket/receivedEOF()``.

### Limits

``WebSocketConfig`` limits a frame (16 MiB by default) and a message (64 MiB). A frame
over the limit is rejected from its header, before its payload arrives. Text is checked
as UTF-8 fragment by fragment, so invalid text fails at the fragment that contains it.

Not supported: permessage-deflate, TLS, and opening sockets.

## Topics

### Connections

- ``WebSocket/WebSocket``
- ``WebSocketConfig``
- ``Role``
- ``Message``
- ``CloseFrame``
- ``CloseCode``

### Opening handshake

- ``ServerHandshake``
- ``ClientHandshake``
- ``ClientRequestBuilder``
- ``clientRequest(_:)-(String)``
- ``deriveAcceptKey(_:)``

### Compression

- ``DeflateConfig``
- ``NegotiatedDeflate``
- ``PerMessageDeflate``
- ``ServerHandshake/response(for:compression:)``

### Frames

- ``Frame``
- ``FrameHeader``
- ``FrameCodec``
- ``OpCode``
- ``applyMask(_:_:)-([UInt8],_)``

### Errors

- ``WebSocketError``
