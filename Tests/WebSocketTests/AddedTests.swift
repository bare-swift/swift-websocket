// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import HTTP
import Testing
@testable import WebSocket

/// Client frames (masked) for a server to read.
func clientFrames(_ frames: [Frame]) -> [UInt8] {
    var out: [UInt8] = []
    for var frame in frames {
        frame.header.mask = [0x37, 0xfa, 0x21, 0x3d]
        frame.format(into: &out)
    }
    return out
}

func readAll(_ ws: inout WebSocket) throws(WebSocketError) -> [Message] {
    var messages: [Message] = []
    while let m = try ws.read() { messages.append(m) }
    return messages
}

/// RFC-0051 W3: what the sans-IO port changes, and protocol rules upstream tests only
/// through Autobahn.
@Suite struct SansIOTests {
    static let sample: [Frame] = [
        .message(Array("Hello, ".utf8) + [0xE2, 0x82], opcode: .data(.text), isFinal: false),
        .ping([1, 2, 3]),
        .message([0xAC] + Array(" world".utf8), opcode: .data(.continue), isFinal: true),
        .message(Array(repeating: 7, count: 300), opcode: .data(.binary), isFinal: true),
        .message(Array(repeating: 9, count: 70_000), opcode: .data(.binary), isFinal: true),
    ]

    static let expected: [Message] = [
        .ping([1, 2, 3]), .text("Hello, € world"), .binary(Array(repeating: 7, count: 300)),
        .binary(Array(repeating: 9, count: 70_000)),
    ]

    @Test func everyByteBoundary() throws {
        let bytes = clientFrames(Self.sample)
        var ws = WebSocket(role: .server)
        var got: [Message] = []
        for byte in bytes {
            ws.feed([byte])
            got += try readAll(&ws)
        }
        #expect(got == Self.expected)
    }

    @Test func splitAtEveryPointOfTheSmallFrames() throws {
        let bytes = clientFrames(Array(Self.sample.prefix(3)))
        for split in 0...bytes.count {
            var ws = WebSocket(role: .server)
            ws.feed(bytes[..<split])
            var got = try readAll(&ws)
            ws.feed(bytes[split...])
            got += try readAll(&ws)
            #expect(got == Array(Self.expected.prefix(2)))
        }
    }

    @Test func writeResumesMidFrame() throws {
        var client = WebSocket(role: .client)
        var server = WebSocket(role: .server)
        let big = (0..<5000).map { UInt8(truncatingIfNeeded: $0) }
        try client.send(.binary(big))
        try client.send(.text("after"))
        var got: [Message] = []
        while client.hasPendingOutput {
            var chunk: [UInt8] = []
            #expect(client.write(into: &chunk, maxBytes: 7) <= 7)
            server.feed(chunk)
            got += try readAll(&server)
        }
        #expect(got == [.binary(big), .text("after")])
    }

    @Test func pingDuringFragmentedMessageIsAnswered() throws {
        var ws = WebSocket(role: .server)
        ws.feed(clientFrames(Array(Self.sample.prefix(3))))
        #expect(try readAll(&ws) == [.ping([1, 2, 3]), .text("Hello, € world")])
        var out: [UInt8] = []
        ws.write(into: &out)
        #expect(out == [0x8a, 0x03, 1, 2, 3])
    }

    @Test func onlyTheLatestPongIsQueued() throws {
        var ws = WebSocket(role: .server)
        ws.feed(clientFrames([.ping([1]), .ping([2])]))
        _ = try ws.read()
        _ = try ws.read()
        var out: [UInt8] = []
        ws.write(into: &out)
        // The first pong went out when the second read flushed it; the second is queued.
        #expect(out == [0x8a, 0x01, 1, 0x8a, 0x01, 2])
    }

    @Test func invalidUTF8FailsAtTheFragmentThatHasIt() throws {
        var ws = WebSocket(role: .server)
        ws.feed(clientFrames([.message(Array("ok".utf8) + [0xE2, 0x82], opcode: .data(.text), isFinal: false)]))
        #expect(try ws.read() == nil)
        // 0x28 cannot continue E2 82; the message has no final frame yet.
        ws.feed(clientFrames([.message([0x28], opcode: .data(.continue), isFinal: false)]))
        #expect(throws: WebSocketError.self) { try ws.read() }
    }

    @Test func incompleteUTF8AtTheEndFails() throws {
        var ws = WebSocket(role: .server)
        ws.feed(clientFrames([
            .message([0xE2, 0x82], opcode: .data(.text), isFinal: false),
            .message([], opcode: .data(.continue), isFinal: true),
        ]))
        #expect(throws: WebSocketError.self) { try ws.read() }
    }

    @Test func invalidUTF8InASingleFrame() {
        var ws = WebSocket(role: .server)
        ws.feed(clientFrames([.message([0xED, 0xA0, 0x80], opcode: .data(.text), isFinal: true)]))  // a surrogate
        #expect(throws: WebSocketError.self) { try ws.read() }
    }

    @Test func frameSizeLimitAtAndOver() throws {
        var at = WebSocket(role: .server, config: WebSocketConfig(maxFrameSize: 4))
        at.feed(clientFrames([.message([1, 2, 3, 4], opcode: .data(.binary), isFinal: true)]))
        #expect(try at.read() == .binary([1, 2, 3, 4]))
        var over = WebSocket(role: .server, config: WebSocketConfig(maxFrameSize: 4))
        // Only the header is fed: the limit is enforced before the payload arrives.
        over.feed(clientFrames([.message([1, 2, 3, 4, 5], opcode: .data(.binary), isFinal: true)]).prefix(6))
        #expect(throws: WebSocketError.messageTooLong(size: 5, maxSize: 4)) { try over.read() }
    }

    @Test func messageSizeLimitAtTheLimit() throws {
        var ws = WebSocket(role: .server, config: WebSocketConfig(maxMessageSize: 4))
        ws.feed(clientFrames([
            .message([1, 2], opcode: .data(.binary), isFinal: false),
            .message([3, 4], opcode: .data(.continue), isFinal: true),
        ]))
        #expect(try ws.read() == .binary([1, 2, 3, 4]))
    }

    @Test func protocolViolations() {
        func failure(_ role: Role, _ bytes: [UInt8], config: WebSocketConfig = WebSocketConfig()) -> WebSocketError? {
            var ws = WebSocket(role: role, config: config)
            ws.feed(bytes)
            do {
                _ = try readAll(&ws)
                return nil
            } catch {
                return error
            }
        }
        #expect(failure(.server, [0x82, 0x01, 0x00]) == .unmaskedFrameFromClient)
        #expect(failure(.server, [0x82, 0x01, 0x00], config: WebSocketConfig(acceptUnmaskedFrames: true)) == nil)
        #expect(failure(.client, clientFrames([.message([0], opcode: .data(.binary), isFinal: true)]))
            == .maskedFrameFromServer)
        #expect(failure(.server, clientFrames([.ping(Array(repeating: 0, count: 126))])) == .controlFrameTooBig)
        var fragmentedPing = Frame.ping([1])
        fragmentedPing.header.isFinal = false
        #expect(failure(.server, clientFrames([fragmentedPing])) == .fragmentedControlFrame)
        var rsv = Frame.message([1], opcode: .data(.binary), isFinal: true)
        rsv.header.rsv1 = true
        #expect(failure(.server, clientFrames([rsv])) == .nonZeroReservedBits)
        #expect(failure(.server, clientFrames([.message([1], opcode: .data(.continue), isFinal: true)]))
            == .unexpectedContinueFrame)
        #expect(failure(.server, clientFrames([
            .message([1], opcode: .data(.text), isFinal: false),
            .message([1], opcode: .data(.text), isFinal: true),
        ])) == .expectedFragment(.text))
        #expect(failure(.server, [0x83, 0x80, 0, 0, 0, 0]) == .invalidOpcode(3))
        #expect(failure(.server, clientFrames([Frame(header: FrameHeader(), payload: [0x03])])) == .invalidCloseSequence)
    }

    @Test func disallowedCloseCodeIsAnsweredWithProtocolError() throws {
        var ws = WebSocket(role: .server)
        ws.feed(clientFrames([.close(CloseFrame(code: .status, reason: ""))]))
        let reply = CloseFrame(code: .protocol, reason: "Protocol violation")
        #expect(try ws.read() == .close(reply))
        #expect(throws: WebSocketError.connectionClosed) { try ws.read() }
        var out: [UInt8] = []
        ws.write(into: &out)
        var expected: [UInt8] = []
        Frame.close(reply).format(into: &expected)
        #expect(out == expected)
    }

    @Test func eofWithoutCloseIsAReset() {
        var ws = WebSocket(role: .client)
        #expect(throws: WebSocketError.resetWithoutClosingHandshake) { try ws.receivedEOF() }
        #expect(throws: WebSocketError.alreadyClosed) { try ws.read() }
    }

    @Test func clientFramesAreMasked() throws {
        var ws = WebSocket(role: .client)
        try ws.send(.text("hi"))
        var out: [UInt8] = []
        ws.write(into: &out)
        #expect(out.count == 2 + 4 + 2)
        #expect(out[1] & 0x80 != 0)
    }

    @Test func lengthEncodings() throws {
        for size in [0, 125, 126, 65535, 65536] {
            let frame = Frame.message(Array(repeating: 1, count: size), opcode: .data(.binary), isFinal: true)
            var out: [UInt8] = []
            frame.format(into: &out)
            #expect(out.count == frame.count)
            let (_, length, used) = try #require(try FrameHeader.parse(out[...]))
            #expect(length == UInt64(size))
            #expect(used == frame.count - size)
        }
    }
}

/// The handshake rules that upstream checks only inside its stream machine.
@Suite struct HandshakeRuleTests {
    @Test func junkAfterRequestIsRejected() throws {
        let handshake = try ClientHandshake(request: try clientRequest("ws://localhost/socket"))
        #expect(throws: WebSocketError.junkAfterRequest) {
            try ServerHandshake.accept((handshake.request + [0x81])[...])
        }
        #expect(try ServerHandshake.accept(handshake.request.dropLast()) == nil)
    }

    @Test func wrongAcceptKeyIsRejected() throws {
        let handshake = try ClientHandshake(request: try clientRequest("ws://localhost/socket"))
        var response = ResponseHead(status: .switchingProtocols)
        _ = response.headers.append(HeaderValue(static: "websocket"), for: .upgrade)
        _ = response.headers.append(HeaderValue(static: "Upgrade"), for: .connection)
        _ = response.headers.append(HeaderValue(static: "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="), for: .secWebsocketAccept)
        #expect(throws: WebSocketError.secWebSocketAcceptKeyMismatch) { try handshake.verify(response) }
        #expect(throws: WebSocketError.http(ResponseHead(status: .forbidden))) {
            try handshake.verify(ResponseHead(status: .forbidden))
        }
    }

    @Test func subprotocols() throws {
        let request = try ClientRequestBuilder(uri: try URI("ws://localhost/chat"))
            .withSubprotocol("v1.chat").withSubprotocol("v2.chat").request()
        let handshake = try ClientHandshake(request: request)
        #expect(handshake.subprotocols == ["v1.chat", "v2.chat"])
        let (_, parsed) = try #require(try ServerHandshake.parseRequest(handshake.request[...]))
        var response = try ServerHandshake.response(for: parsed)
        #expect(throws: WebSocketError.noSubProtocol) { try handshake.verify(response) }
        _ = response.headers.append(HeaderValue(static: "v2.chat"), for: .secWebsocketProtocol)
        try handshake.verify(response)
        _ = response.headers.replaceValues(for: .secWebsocketProtocol, with: HeaderValue(static: "v3.chat"))
        #expect(throws: WebSocketError.invalidSubProtocol) { try handshake.verify(response) }
    }

    @Test func requestChecks() throws {
        #expect(throws: WebSocketError.unsupportedURLScheme) {
            try ClientHandshake(request: try clientRequest("http://localhost/"))
        }
        let get10 = Array("GET / HTTP/1.0\r\nHost: x\r\n\r\n".utf8)
        #expect(throws: WebSocketError.wrongHTTPVersion) { try ServerHandshake.parseRequest(get10[...]) }
        let post = Array("POST / HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
        #expect(throws: WebSocketError.wrongHTTPMethod) { try ServerHandshake.parseRequest(post[...]) }
        let plain = Array("GET / HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
        let (_, req) = try #require(try ServerHandshake.parseRequest(plain[...]))
        #expect(throws: WebSocketError.missingConnectionUpgradeHeader) { try ServerHandshake.response(for: req) }
    }

    @Test func responseBytes() throws {
        let data = Array(("GET /chat HTTP/1.1\r\nHost: server.example.com\r\nUpgrade: websocket\r\n"
            + "Connection: keep-alive, Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
            + "Sec-WebSocket-Version: 13\r\n\r\n").utf8)
        let (_, bytes) = try #require(try ServerHandshake.accept(data[...]))
        #expect(String(decoding: bytes, as: UTF8.self) == "HTTP/1.1 101 Switching Protocols\r\nconnection: Upgrade\r\n"
            + "upgrade: websocket\r\nsec-websocket-accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n")
    }
}
