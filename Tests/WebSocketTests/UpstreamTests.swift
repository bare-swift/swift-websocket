// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import HTTP
import Testing
@testable import WebSocket

// Ported from tungstenite 0.30.0. Each suite names the upstream module.

/// `src/protocol/frame/coding.rs`
@Suite struct CodingTests {
    @Test func opcodeFromU8() {
        #expect(OpCode(2) == .data(.binary))
    }

    @Test func opcodeIntoU8() {
        #expect(UInt8(OpCode.data(.text)) == 1)
    }

    @Test func closecodeFromU16() {
        #expect(CloseCode(1008) == .policy)
    }

    @Test func closecodeIntoU16() {
        #expect(CloseCode.away.code == 1001)
    }
}

/// `src/protocol/frame/frame.rs`
@Suite struct FrameTests {
    @Test func parse() throws {
        let raw: [UInt8] = [0x82, 0x07, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07]
        let (header, length, used) = try #require(try FrameHeader.parse(raw[...]))
        #expect(length == 7)
        let frame = Frame(header: header, payload: Array(raw[used...]))
        #expect(frame.payload == [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07])
    }

    @Test func format() {
        let frame = Frame.ping([0x01, 0x02])
        var buf: [UInt8] = []
        buf.reserveCapacity(frame.count)
        frame.format(into: &buf)
        #expect(buf == [0x89, 0x02, 0x01, 0x02])
    }

    /// `format_into_buf` is the same function in this port: `format(into:)` appends.
    @Test func formatIntoBuf() {
        let frame = Frame.ping([0x01, 0x02])
        var buf: [UInt8] = []
        frame.format(into: &buf)
        #expect(buf == [0x89, 0x02, 0x01, 0x02])
    }

    @Test func display() {
        let f = Frame.message(Array("hi there".utf8), opcode: .data(.text), isFinal: true)
        #expect(f.description.contains("payload:"))
    }
}

/// `src/protocol/frame/mask.rs`
@Suite struct MaskTests {
    @Test func applyMaskMatchesFallback() {
        let mask: [UInt8] = [0x6d, 0xb6, 0xb2, 0x80]
        let unmasked: [UInt8] = [
            0xf3, 0x00, 0x01, 0x02, 0x03, 0x80, 0x81, 0x82, 0xff, 0xfe, 0x00, 0x17, 0x74, 0xf9, 0x12, 0x03,
        ]
        for dataLen in 0...unmasked.count {
            let data = Array(unmasked[0..<dataLen])
            // Check masking with different alignment.
            for off in 0...3 where data.count >= off {
                var masked = data
                applyMaskFallback(&masked[off...], mask)
                var fast = data
                applyMask(&fast[off...], mask)
                #expect(masked == fast)
            }
        }
    }
}

/// `src/protocol/frame/mod.rs` (`FrameSocket` is `FrameCodec` here)
@Suite struct FrameSocketTests {
    @Test func readFrames() throws {
        var sock = FrameCodec()
        sock.feed([0x82, 0x07, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x82, 0x03, 0x03, 0x02, 0x01, 0x99])
        #expect(try sock.read(maxSize: nil)?.payload == [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07])
        #expect(try sock.read(maxSize: nil)?.payload == [0x03, 0x02, 0x01])
        #expect(try sock.read(maxSize: nil) == nil)
        #expect(Array(sock.remaining) == [0x99])
    }

    @Test func fromPartiallyRead() throws {
        var sock = FrameCodec(partiallyRead: [0x82, 0x07, 0x01])
        sock.feed([0x02, 0x03, 0x04, 0x05, 0x06, 0x07])
        #expect(try sock.read(maxSize: nil)?.payload == [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07])
    }

    @Test func writeFrames() {
        let sock = FrameCodec()
        var buf: [UInt8] = []
        sock.write(.ping([0x04, 0x05]), into: &buf)
        sock.write(.pong([0x01]), into: &buf)
        #expect(buf == [0x89, 0x02, 0x04, 0x05, 0x8a, 0x01, 0x01])
    }

    @Test func parseOverflow() {
        var sock = FrameCodec()
        sock.feed([0x83, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00])
        _ = try? sock.read(maxSize: nil)  // should not crash
    }

    @Test func sizeLimitHit() {
        var sock = FrameCodec()
        sock.feed([0x82, 0x07, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07])
        #expect(throws: WebSocketError.messageTooLong(size: 7, maxSize: 5)) { try sock.read(maxSize: 5) }
    }

    /// `length_above_usize_max_rejected` runs only on 32-bit targets upstream. Here a
    /// length above `Int.max` is rejected on every target.
    @Test func lengthAboveIntMaxRejected() {
        var sock = FrameCodec()
        sock.feed([0x82, 0x7f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])
        #expect(throws: WebSocketError.messageTooLong(size: Int.max, maxSize: Int.max)) { try sock.read(maxSize: nil) }
    }
}

/// `src/protocol/mod.rs`
@Suite struct ProtocolTests {
    @Test func receiveMessages() throws {
        var socket = WebSocket(role: .client)
        socket.feed([
            0x89, 0x02, 0x01, 0x02, 0x8a, 0x01, 0x03, 0x01, 0x07, 0x48, 0x65, 0x6c, 0x6c, 0x6f,
            0x2c, 0x20, 0x80, 0x06, 0x57, 0x6f, 0x72, 0x6c, 0x64, 0x21, 0x82, 0x03, 0x01, 0x02, 0x03,
        ])
        #expect(try socket.read() == .ping([1, 2]))
        #expect(try socket.read() == .pong([3]))
        #expect(try socket.read() == .text("Hello, World!"))
        #expect(try socket.read() == .binary([0x01, 0x02, 0x03]))
    }

    @Test func sizeLimitingTextFragmented() {
        var socket = WebSocket(role: .client, config: WebSocketConfig(maxMessageSize: 10))
        socket.feed([
            0x01, 0x07, 0x48, 0x65, 0x6c, 0x6c, 0x6f, 0x2c, 0x20, 0x80, 0x06, 0x57, 0x6f, 0x72, 0x6c, 0x64, 0x21,
        ])
        #expect(throws: WebSocketError.messageTooLong(size: 13, maxSize: 10)) { try socket.read() }
    }

    @Test func sizeLimitingBinary() {
        var socket = WebSocket(role: .client, config: WebSocketConfig(maxMessageSize: 2))
        socket.feed([0x82, 0x03, 0x01, 0x02, 0x03])
        #expect(throws: WebSocketError.messageTooLong(size: 3, maxSize: 2)) { try socket.read() }
    }
}

/// `src/protocol/message.rs`
@Suite struct MessageTests {
    @Test func display() {
        #expect(Message.text("test").description == "test")
        #expect(Message.binary([0, 1, 3, 4, 241]).description == "Binary Data<length=5>")
    }

    @Test func binaryConvert() {
        let bin: [UInt8] = [6, 7, 8, 9, 10, 241]
        let msg = Message(bin[...])
        #expect(msg.isBinary)
        #expect(throws: WebSocketError.self) { try msg.text() }
    }

    /// `binary_convert_bytes` and `binary_convert_vec` differ upstream only in the input
    /// type (`Bytes`, `Vec<u8>`); both are `[UInt8]` here.
    @Test func binaryConvertVec() {
        let msg = Message([6, 7, 8, 9, 10, 241] as [UInt8])
        #expect(msg.isBinary)
        #expect(throws: WebSocketError.self) { try msg.text() }
    }

    @Test func binaryConvertIntoBytes() {
        let bin: [UInt8] = [6, 7, 8, 9, 10, 241]
        #expect(Message(bin).data == bin)
    }

    @Test func textConvert() {
        #expect(Message("kiwotsukete").isText)
    }
}

/// `src/handshake/mod.rs`
@Suite struct HandshakeTests {
    @Test func keyConversion() {
        // Example from RFC 6455.
        #expect(deriveAcceptKey("dGhlIHNhbXBsZSBub25jZQ==".utf8) == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }
}

/// `src/handshake/headers.rs`
@Suite struct HeadersTests {
    @Test func headers() throws {
        let data = Array("Host: foo.com\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n".utf8)
        let (_, hdr) = try #require(try parseHeaders(data[...]))
        #expect(hdr["Host"]?.description == "foo.com")
        #expect(hdr["Upgrade"]?.description == "websocket")
        #expect(hdr["Connection"]?.description == "Upgrade")
    }

    @Test func headersIter() throws {
        let data = Array(("Host: foo.com\r\nSec-WebSocket-Extensions: permessage-deflate\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-ExtenSIONS: permessage-unknown\r\nUpgrade: websocket\r\n\r\n").utf8)
        let (_, hdr) = try #require(try parseHeaders(data[...]))
        let values = hdr.values(for: "Sec-WebSocket-Extensions").map(\.description)
        #expect(values == ["permessage-deflate", "permessage-unknown"])
    }

    @Test func headersIncomplete() throws {
        let data = Array("Host: foo.com\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n".utf8)
        #expect(try parseHeaders(data[...]) == nil)
    }
}

/// `src/handshake/server.rs`
@Suite struct ServerHandshakeTests {
    func request(key: String) throws -> RequestHead {
        let data = Array(("GET /script.ws HTTP/1.1\r\nHost: foo.com\r\nConnection: upgrade\r\nUpgrade: websocket\r\n"
            + "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: \(key)\r\n\r\n").utf8)
        return try #require(try ServerHandshake.parseRequest(data[...])).request
    }

    func expectInvalidKey(_ key: String) throws {
        let req = try request(key: key)
        #expect(throws: WebSocketError.invalidSecWebSocketKey) { try ServerHandshake.response(for: req) }
    }

    @Test func requestParsing() throws {
        let data = Array("GET /script.ws HTTP/1.1\r\nHost: foo.com\r\n\r\n".utf8)
        let (_, req) = try #require(try ServerHandshake.parseRequest(data[...]))
        #expect(req.uri.path == "/script.ws")
        #expect(req.headers["Host"]?.description == "foo.com")
    }

    @Test func requestReplying() throws {
        let response = try ServerHandshake.response(for: try request(key: "dGhlIHNhbXBsZSBub25jZQ=="))
        #expect(response.headers["Sec-WebSocket-Accept"]?.description == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    @Test func invalidKeyEmpty() throws { try expectInvalidKey("") }
    @Test func invalidKeyTooLong() throws { try expectInvalidKey("dGhlIHNhbXBsZSBub25jZQ==AAAAAAAAAA") }
    @Test func invalidKeyBase64Symbol() throws { try expectInvalidKey("dGhlIHNhbXBsZSBub25jZQ!!") }
    @Test func invalidKeyDecodedLength() throws { try expectInvalidKey("AAAAAAAAAAAAAAAAAAAAAAAA") }

    @Test func validKey() throws {
        _ = try ServerHandshake.response(for: try request(key: "dGhlIHNhbXBsZSBub25jZQ=="))
    }
}

/// `src/handshake/client.rs`
@Suite struct ClientHandshakeTests {
    @Test func randomKeys() {
        let k1 = ClientHandshake.generateKey()
        let k2 = ClientHandshake.generateKey()
        #expect(k1 != k2)
        #expect(k1.count == 24 && k2.count == 24)
        #expect(k1.hasSuffix("==") && k2.hasSuffix("=="))
        #expect(!k1.prefix(22).contains("=") && !k2.prefix(22).contains("="))
    }

    func expected(host: String, key: String) -> [UInt8] {
        Array(("GET /getCaseCount HTTP/1.1\r\nHost: \(host)\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"
            + "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: \(key)\r\n\r\n").utf8)
    }

    @Test func requestFormatting() throws {
        let (request, key) = try ClientHandshake.generateRequest(try clientRequest("ws://localhost/getCaseCount"))
        #expect(request == expected(host: "localhost", key: key))
    }

    @Test func requestFormattingWithHost() throws {
        let (request, key) = try ClientHandshake.generateRequest(try clientRequest("wss://localhost:9001/getCaseCount"))
        #expect(request == expected(host: "localhost:9001", key: key))
    }

    @Test func requestFormattingWithAt() throws {
        let (request, key) = try ClientHandshake.generateRequest(
            try clientRequest("wss://user:pass@localhost:9001/getCaseCount"))
        #expect(request == expected(host: "localhost:9001", key: key))
    }

    @Test func responseParsing() throws {
        let data = Array("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n".utf8)
        let (_, resp) = try #require(try ClientHandshake.parseResponse(data[...]))
        #expect(resp.status == .ok)
        #expect(resp.headers["Content-Type"]?.description == "text/html")
    }

    @Test func invalidCustomRequest() {
        let request = RequestHead(method: .get)
        #expect(throws: WebSocketError.self) { try ClientHandshake.generateRequest(request) }
    }

    @Test func requestWithNonASCIIHeader() throws {
        var request = try clientRequest("ws://localhost/path")
        // UTF-8 "Montréal".
        _ = request.headers.insert(try HeaderValue(bytes: Array("Montr".utf8) + [0xc3, 0xa9] + Array("al".utf8)),
                                   for: try HeaderName("X-City"))
        let (bytes, _) = try ClientHandshake.generateRequest(request)
        let expected = Array("x-city: Montr".utf8) + [0xc3, 0xa9] + Array("al\r\n".utf8)
        #expect(bytes.contains(subsequence: expected))
    }

    @Test func requestWithLatin1Header() throws {
        var request = try clientRequest("ws://localhost/path")
        // "café" in Latin-1: not UTF-8, but a valid header value.
        _ = request.headers.insert(try HeaderValue(bytes: Array("caf".utf8) + [0xe9]), for: try HeaderName("X-Test"))
        let (bytes, _) = try ClientHandshake.generateRequest(request)
        let expected = Array("x-test: caf".utf8) + [0xe9] + Array("\r\n".utf8)
        #expect(bytes.contains(subsequence: expected))
    }
}

extension Array where Element == UInt8 {
    func contains(subsequence: [UInt8]) -> Bool {
        guard subsequence.count <= count else { return false }
        for i in 0...(count - subsequence.count) where self[i..<i + subsequence.count].elementsEqual(subsequence) {
            return true
        }
        return false
    }
}
