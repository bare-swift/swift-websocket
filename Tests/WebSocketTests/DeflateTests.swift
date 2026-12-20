// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import HTTP
import Testing
@testable import WebSocket

private func headers(_ values: String...) -> HeaderMap<HeaderValue> {
    var map = HeaderMap<HeaderValue>()
    for value in values { _ = map.append(try! HeaderValue(value), for: .secWebsocketExtensions) }
    return map
}

private let defaultResponse = "permessage-deflate; server_no_context_takeover; client_no_context_takeover"
private let defaultNegotiated = NegotiatedDeflate(
    serverMaxWindowBits: 15, clientMaxWindowBits: 15, compressReset: true, decompressReset: true, level: .fast)

private func expectDefault(_ headers: HeaderMap<HeaderValue>) throws {
    let (negotiated, response) = try #require(try PerMessageDeflate.negotiateServer(headers, config: DeflateConfig()))
    #expect(response == defaultResponse)
    #expect(negotiated == defaultNegotiated)
}

/// `ratchet_deflate` 1.2.1's `src/tests.rs`: all 17 tests.
@Suite struct RatchetDeflateTests {
    @Test func appliesHeaders() {
        func offer(client: Int, serverTakeover: Bool, clientTakeover: Bool) -> String {
            DeflateConfig(
                serverMaxWindowBits: 15, clientMaxWindowBits: client, requestServerNoContextTakeover: serverTakeover,
                requestClientNoContextTakeover: clientTakeover, acceptNoContextTakeover: false
            ).offer
        }
        #expect(offer(client: 15, serverTakeover: false, clientTakeover: false) == "permessage-deflate; client_max_window_bits")
        #expect(
            offer(client: 8, serverTakeover: false, clientTakeover: false)
                == "permessage-deflate; client_max_window_bits=8; server_max_window_bits=15")
        #expect(
            offer(client: 8, serverTakeover: true, clientTakeover: true)
                == "permessage-deflate; client_max_window_bits=8; server_max_window_bits=15; server_no_context_takeover; client_no_context_takeover")
        #expect(
            offer(client: 15, serverTakeover: true, clientTakeover: true)
                == "permessage-deflate; client_max_window_bits; server_no_context_takeover; client_no_context_takeover")
        #expect(
            offer(client: 15, serverTakeover: false, clientTakeover: true)
                == "permessage-deflate; client_max_window_bits; client_no_context_takeover")
    }

    @Test func requestNegotiatesNothing() throws {
        #expect(try PerMessageDeflate.negotiateServer(HeaderMap(), config: DeflateConfig()) == nil)
    }

    @Test func requestNegotiatesDefaultSpaces() throws {
        try expectDefault(headers("permessage-deflate; client_max_window_bits; server_no_context_takeover; client_no_context_takeover"))
        try expectDefault(headers("permessage-deflate;         client_max_window_bits    ; server_no_context_takeover      ;     client_no_context_takeover"))
    }

    @Test func requestNegotiatesNoSpaces() throws {
        try expectDefault(headers("permessage-deflate;client_max_window_bits;server_no_context_takeover;client_no_context_takeover"))
    }

    @Test func requestUnknownHeader() throws {
        #expect(try PerMessageDeflate.negotiateServer(headers("permessage-bzip"), config: DeflateConfig()) == nil)
    }

    @Test func requestMixedHeadersWithUnknown() throws {
        try expectDefault(headers(
            "permessage-bzip",
            "permessage-deflate; client_max_window_bits; server_no_context_takeover; client_no_context_takeover"))
    }

    @Test func requestMixedHeadersWithUnnegotiable() throws {
        try expectDefault(headers(
            "permessage-bzip",
            "permessage-deflate; client_max_window_bits=7; server_max_window_bits=8; server_no_context_takeover; client_no_context_takeover",
            "permessage-deflate; client_max_window_bits; server_no_context_takeover; client_no_context_takeover"))
    }

    @Test func requestTruncatedHeaders() throws {
        try expectDefault(headers(
            "permessage-deflate; client_max_window_bits=7; server_max_window_bits=8; server_no_context_takeover; client_no_context_takeover,                   permessage-deflate; client_max_window_bits; server_no_context_takeover; client_no_context_takeover"))
    }

    @Test func requestNoAcceptNoContextTakeover() throws {
        let config = DeflateConfig(acceptNoContextTakeover: false)
        let (negotiated, response) = try #require(try PerMessageDeflate.negotiateServer(headers(
            "permessage-deflate; client_max_window_bits=7; server_max_window_bits=8; server_no_context_takeover; client_no_context_takeover,                   permessage-deflate; client_max_window_bits; server_no_context_takeover; client_no_context_takeover"),
            config: config))
        #expect(response == "permessage-deflate; client_no_context_takeover")
        #expect(negotiated == NegotiatedDeflate(compressReset: false, decompressReset: true, level: .fast))
    }

    @Test func requestMalformattedWindowBits() {
        let invalid = WebSocketError.extensionNegotiation(PerMessageDeflate.invalidMaxWindowBits)
        #expect(throws: invalid) {
            try PerMessageDeflate.negotiateServer(
                headers("permessage-deflate; client_max_window_bits=2.71828; server_max_window_bits=3.14159"), config: DeflateConfig())
        }
        #expect(throws: invalid) {
            try PerMessageDeflate.negotiateServer(
                headers("permessage-deflate; client_max_window_bits=666; server_max_window_bits=3.14159"), config: DeflateConfig())
        }
    }

    @Test func requestUnknownParameter() {
        #expect(throws: WebSocketError.extensionNegotiation("Unknown permessage-deflate parameter: peer_max_window_bits")) {
            try PerMessageDeflate.negotiateServer(headers("permessage-deflate; peer_max_window_bits"), config: DeflateConfig())
        }
    }

    @Test func responseNoExt() throws {
        #expect(try PerMessageDeflate.negotiateClient(HeaderMap(), config: DeflateConfig()) == nil)
    }

    @Test func responseUnknownExt() throws {
        #expect(try PerMessageDeflate.negotiateClient(headers("permessage-bzip"), config: DeflateConfig()) == nil)
    }

    @Test func responseDuplicateParam() {
        #expect(throws: WebSocketError.extensionNegotiation("Duplicate permessage-deflate parameter: server_no_context_takeover")) {
            try PerMessageDeflate.negotiateClient(
                headers("permessage-deflate;server_no_context_takeover;server_no_context_takeover"), config: DeflateConfig())
        }
    }

    @Test func responseInvalidMaxBits() {
        #expect(throws: WebSocketError.extensionNegotiation(PerMessageDeflate.invalidMaxWindowBits)) {
            try PerMessageDeflate.negotiateClient(headers("permessage-deflate;server_max_window_bits=666"), config: DeflateConfig())
        }
    }

    @Test func responseUnknownParam() {
        #expect(throws: WebSocketError.extensionNegotiation("Unknown permessage-deflate parameter: invalid=param")) {
            try PerMessageDeflate.negotiateClient(headers("permessage-deflate;invalid=param"), config: DeflateConfig())
        }
    }

    @Test func responseNoContextTakeover() {
        #expect(throws: WebSocketError.extensionNegotiation("The client requires context takeover")) {
            try PerMessageDeflate.negotiateClient(
                headers("permessage-deflate;client_no_context_takeover"), config: DeflateConfig(acceptNoContextTakeover: false))
        }
    }
}

/// A client and server that agreed on permessage-deflate through the real handshake.
private struct DeflatePair {
    var client: WebSocket
    var server: WebSocket

    init(client clientConfig: DeflateConfig = DeflateConfig(), server serverConfig: DeflateConfig = DeflateConfig(),
         config: WebSocketConfig = WebSocketConfig()) throws {
        var request = try clientRequest("ws://localhost/socket")
        request.headers.insert(try HeaderValue(clientConfig.offer), for: .secWebsocketExtensions)
        let handshake = try ClientHandshake(request: request)
        let (_, parsed) = try #require(try ServerHandshake.parseRequest(handshake.request[...]))
        let (response, serverDeflate) = try ServerHandshake.response(for: parsed, compression: serverConfig)
        try handshake.verify(response)
        let clientDeflate = try PerMessageDeflate.negotiateClient(response.headers, config: clientConfig)
        client = WebSocket(role: .client, config: config, deflate: clientDeflate)
        server = WebSocket(role: .server, config: config, deflate: serverDeflate)
    }

    mutating func clientToServer() {
        var bytes: [UInt8] = []
        client.write(into: &bytes)
        server.feed(bytes)
    }

    mutating func serverToClient() {
        var bytes: [UInt8] = []
        server.write(into: &bytes)
        client.feed(bytes)
    }
}

/// Frames a client sends, masked, for feeding a server by hand.
private func clientFrames(_ frames: Frame...) -> [UInt8] {
    var output: [UInt8] = []
    for var frame in frames {
        frame.setRandomMask()
        frame.format(into: &output)
    }
    return output
}

/// What the port adds or changes (RFC-0052 P2).
@Suite struct DeflateAddedTests {
    @Test func compressedRoundTripBothWays() throws {
        var pair = try DeflatePair()
        #expect(pair.client.negotiatedDeflate != nil && pair.server.negotiatedDeflate != nil)
        let text = String(repeating: "{\"event\":\"tick\",\"value\":42} ", count: 200)
        try pair.client.send(.text(text))
        var wire: [UInt8] = []
        pair.client.write(into: &wire)
        #expect(wire.count < text.utf8.count / 10)  // it really is compressed
        #expect(wire[0] & 0x40 != 0)  // RSV1
        pair.server.feed(wire)
        #expect(try pair.server.read() == .text(text))

        let binary = (0..<5_000).map { UInt8($0 % 7) }
        try pair.server.send(.binary(binary))
        pair.serverToClient()
        #expect(try pair.client.read() == .binary(binary))
    }

    @Test func manyMessagesKeepWorking() throws {
        var pair = try DeflatePair(client: DeflateConfig(requestServerNoContextTakeover: false, requestClientNoContextTakeover: false))
        #expect(pair.server.negotiatedDeflate?.decompressReset == false)
        for index in 0..<50 {
            try pair.client.send(.text("message number \(index), message number \(index)"))
            pair.clientToServer()
            #expect(try pair.server.read() == .text("message number \(index), message number \(index)"))
        }
    }

    @Test func contextTakeoverShrinksRepeats() throws {
        // swift-deflate 0.8 (RFC-0053): with takeover, a repeat refers back into the last
        // message. Without it, every message is compressed on its own.
        let text = String(repeating: "{\"event\":\"tick\",\"id\":7,\"ok\":true} ", count: 30)
        for takeover in [true, false] {
            var pair = try DeflatePair(client: DeflateConfig(
                requestServerNoContextTakeover: !takeover, requestClientNoContextTakeover: !takeover))
            #expect(pair.client.negotiatedDeflate?.compressReset == !takeover)
            var sizes: [Int] = []
            for _ in 0..<3 {
                try pair.client.send(.text(text))
                var wire: [UInt8] = []
                pair.client.write(into: &wire)
                sizes.append(wire.count)
                pair.server.feed(wire)
                #expect(try pair.server.read() == .text(text))
            }
            if takeover {
                #expect(sizes[1] < sizes[0] / 2 && sizes[2] < sizes[0] / 2, "\(sizes)")
            } else {
                #expect(Set(sizes).count == 1, "\(sizes)")
            }
        }
    }

    @Test func emptyMessageIsSentUncompressed() throws {
        var pair = try DeflatePair()
        try pair.client.send(.text(""))
        var wire: [UInt8] = []
        pair.client.write(into: &wire)
        #expect(wire[0] & 0x40 == 0)
        pair.server.feed(wire)
        #expect(try pair.server.read() == .text(""))
    }

    @Test func zlibMessagesWithContextTakeover() throws {
        // Python: one compressobj(6, DEFLATED, -15) for both messages, each flushed with
        // Z_SYNC_FLUSH and the 00 00 FF FF tail removed. The second refers into the first.
        func hex(_ s: String) -> [UInt8] {
            stride(from: 0, to: s.count, by: 2).map { i in
                UInt8(s[s.index(s.startIndex, offsetBy: i)..<s.index(s.startIndex, offsetBy: i + 2)], radix: 16)!
            }
        }
        var server = WebSocket(role: .server, deflate: NegotiatedDeflate())
        var first = Frame.message(hex("f248cdc9c9d751f040a1ca53938af393b3534b140100"), opcode: .data(.text), isFinal: true)
        first.header.rsv1 = true
        var second = Frame.message(hex("f2c02bad90989e9899a70800"), opcode: .data(.text), isFinal: true)
        second.header.rsv1 = true
        server.feed(clientFrames(first, second))
        #expect(try server.read() == .text("Hello, Hello, Hello, websocket!"))
        #expect(try server.read() == .text("Hello, Hello, Hello, websocket again!"))

        // With client_no_context_takeover agreed, the second cannot be decoded.
        var resetting = WebSocket(role: .server, deflate: NegotiatedDeflate(decompressReset: true))
        resetting.feed(clientFrames(first, second))
        _ = try resetting.read()
        #expect(throws: WebSocketError.compression("invalidDistance")) { try resetting.read() }
    }

    @Test func fragmentedCompressedMessage() throws {
        var pair = try DeflatePair()
        var sender = DeflateState(NegotiatedDeflate(), role: .client, maxMessageSize: nil)
        let compressed = sender.compress(Array(String(repeating: "fragment ", count: 100).utf8))
        let cut = compressed.count / 2
        var first = Frame.message(Array(compressed[..<cut]), opcode: .data(.text), isFinal: false)
        first.header.rsv1 = true
        let rest = Frame.message(Array(compressed[cut...]), opcode: .data(.continue), isFinal: true)
        // A ping between the fragments is answered and does not disturb the message.
        pair.server.feed(clientFrames(first, .ping([1]), rest))
        #expect(try pair.server.read() == .ping([1]))
        #expect(try pair.server.read() == .text(String(repeating: "fragment ", count: 100)))
    }

    @Test func rsv1OnControlFrameIsAnError() throws {
        var server = WebSocket(role: .server, deflate: NegotiatedDeflate())
        var ping = Frame.ping([1])
        ping.header.rsv1 = true
        server.feed(clientFrames(ping))
        #expect(throws: WebSocketError.nonZeroReservedBits) { try server.read() }
    }

    @Test func rsv1OnContinuationFrameIsAnError() throws {
        var server = WebSocket(role: .server, deflate: NegotiatedDeflate())
        let first = Frame.message(Array("a".utf8), opcode: .data(.text), isFinal: false)
        var rest = Frame.message(Array("b".utf8), opcode: .data(.continue), isFinal: true)
        rest.header.rsv1 = true
        server.feed(clientFrames(first, rest))
        #expect(throws: WebSocketError.nonZeroReservedBits) { try server.read() }
    }

    @Test func rsv1WithoutNegotiationIsAnError() throws {
        var server = WebSocket(role: .server)
        var frame = Frame.message([0x00], opcode: .data(.binary), isFinal: true)
        frame.header.rsv1 = true
        server.feed(clientFrames(frame))
        #expect(throws: WebSocketError.nonZeroReservedBits) { try server.read() }
    }

    @Test func decompressedSizeIsLimited() throws {
        var pair = try DeflatePair(config: WebSocketConfig(maxMessageSize: 1_000))
        try pair.client.send(.binary([UInt8](repeating: 0, count: 1_000)))  // at the limit
        pair.clientToServer()
        #expect(try pair.server.read()?.count == 1_000)
        try pair.client.send(.binary([UInt8](repeating: 0, count: 100_000)))  // 100 KB of zeros: tiny compressed
        var wire: [UInt8] = []
        pair.client.write(into: &wire)
        #expect(wire.count < 1_000)
        pair.server.feed(wire)
        #expect(throws: WebSocketError.messageTooLong(size: 1_001, maxSize: 1_000)) { try pair.server.read() }
    }

    @Test func invalidUTF8InsideCompressedText() throws {
        var pair = try DeflatePair()
        var sender = DeflateState(NegotiatedDeflate(), role: .client, maxMessageSize: nil)
        var frame = Frame.message(sender.compress([0xC3, 0x28]), opcode: .data(.text), isFinal: true)
        frame.header.rsv1 = true
        pair.server.feed(clientFrames(frame))
        #expect(throws: WebSocketError.self) { try pair.server.read() }
    }

    @Test func serverEchoesAcceptedServerMaxWindowBits() throws {
        let (negotiated, response) = try #require(try PerMessageDeflate.negotiateServer(
            headers("permessage-deflate; server_max_window_bits=10; client_max_window_bits"), config: DeflateConfig()))
        #expect(response == "permessage-deflate; server_max_window_bits=10")
        #expect(negotiated.serverMaxWindowBits == 10)
        // The client accepts the answer and both ends agree.
        let client = try #require(try PerMessageDeflate.negotiateClient(
            headers(response), config: DeflateConfig(serverMaxWindowBits: 15)))
        #expect(client.serverMaxWindowBits == 10)
    }

    @Test func eightBitWindowWorks() throws {
        var pair = try DeflatePair(client: DeflateConfig(serverMaxWindowBits: 8, clientMaxWindowBits: 8))
        #expect(pair.server.negotiatedDeflate?.clientMaxWindowBits == 8)
        let text = String(repeating: "window eight ", count: 300)
        try pair.server.send(.text(text))
        pair.serverToClient()
        #expect(try pair.client.read() == .text(text))
    }

    @Test func noOfferMeansNoCompression() throws {
        let request = try clientRequest("ws://localhost/socket")
        let handshake = try ClientHandshake(request: request)
        let (_, parsed) = try #require(try ServerHandshake.parseRequest(handshake.request[...]))
        let (response, deflate) = try ServerHandshake.response(for: parsed, compression: DeflateConfig())
        #expect(deflate == nil)
        #expect(response.headers[.secWebsocketExtensions] == nil)
    }
}
