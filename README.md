# swift-websocket

The WebSocket protocol (RFC 6455) for Swift, without I/O. It's translated from the Rust [`tungstenite`](https://crates.io/crates/tungstenite) crate (0.30.0). It's Sendable and Foundation-free.

Part of the [bare-swift](https://github.com/bare-swift) ecosystem. The design is [RFC-0051](https://github.com/bare-swift/bare-swift/blob/main/rfcs/0051-websocket.md). The handshake uses [swift-http](https://github.com/bare-swift/swift-http) types, [swift-http1](https://github.com/bare-swift/swift-http1)'s parser, and [swift-sha1](https://github.com/bare-swift/swift-sha1) and [swift-base64](https://github.com/bare-swift/swift-base64) for the accept key.

"Sans-IO" means the package never touches a socket. You feed it the bytes you read, it returns messages, and it appends the bytes to write (including pongs and close replies) to a buffer you own.

## Install

```swift
.package(url: "https://github.com/bare-swift/swift-websocket.git", from: "0.2.1")
```

```swift
.product(name: "WebSocket", package: "swift-websocket")
```

## Usage

```swift
import WebSocket

// Server: answer the opening handshake.
guard let (_, response) = try ServerHandshake.accept(requestBytes[...]) else { return }  // read more
// write `response` to the socket

var ws = WebSocket(role: .server)
ws.feed(bytesFromSocket)
while let message = try ws.read() {
    if case .text(let text) = message { try ws.send(.text(text)) }   // echo
}
var output: [UInt8] = []
ws.write(into: &output)   // write `output` to the socket
```

```swift
// Client
let handshake = try ClientHandshake(request: try clientRequest("ws://localhost:8080/chat"))
// write handshake.request; read until the response head is complete
if let (consumed, response) = try ClientHandshake.parseResponse(input[...]) {
    try handshake.verify(response)
    var ws = WebSocket(partiallyRead: input[consumed...], role: .client)
    try ws.send(.text("hello"))
}
```

When `read()` or `send(_:)` throws `WebSocketError.connectionClosed`, the close handshake is over: write out what is pending and close the socket. Call `receivedEOF()` when the socket reaches end of stream.

## Limits

`WebSocketConfig` keeps tungstenite's defaults: frames up to 16 MiB, messages up to 64 MiB, and unmasked client frames rejected. Text is validated as UTF-8 fragment by fragment.

## Compression

permessage-deflate (RFC 7692) is ported from `ratchet_deflate` 1.2.1 and is off unless both ends agree:

```swift
// Server
let (response, deflate) = try ServerHandshake.response(for: request, compression: DeflateConfig())
var ws = WebSocket(role: .server, deflate: deflate)   // nil if the client did not offer it

// Client: add DeflateConfig().offer as Sec-WebSocket-Extensions to the request, then
let deflate = try PerMessageDeflate.negotiateClient(response.headers, config: DeflateConfig())
```

`maxMessageSize` limits the decompressed size, checked while decompressing. Compression can leak secrets when they share a message with text an attacker controls (CRIME/BREACH, RFC 7692 § 9). Do not turn it on for such messages.

Not supported: TLS and a connector that opens sockets (RFC-0051 D6).

## License

Apache 2.0 with LLVM exceptions. See [LICENSE](LICENSE).
