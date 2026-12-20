// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import HTTP
import Testing
@testable import WebSocket

/// A client and a server connected in memory, after a real handshake.
struct Pair {
    var client: WebSocket
    var server: WebSocket

    init(config: WebSocketConfig = WebSocketConfig()) throws {
        let handshake = try ClientHandshake(request: try clientRequest("ws://localhost/socket"))
        let (_, responseBytes) = try #require(try ServerHandshake.accept(handshake.request[...]))
        let (consumed, response) = try #require(try ClientHandshake.parseResponse(responseBytes[...]))
        #expect(consumed == responseBytes.count)
        try handshake.verify(response)
        client = WebSocket(partiallyRead: responseBytes[consumed...], role: .client, config: config)
        server = WebSocket(role: .server, config: config)
    }

    /// Moves everything the client has written to the server.
    mutating func clientToServer() {
        var bytes: [UInt8] = []
        client.write(into: &bytes)
        server.feed(bytes)
    }

    /// Moves everything the server has written to the client.
    mutating func serverToClient() {
        var bytes: [UInt8] = []
        server.write(into: &bytes)
        client.feed(bytes)
    }
}

/// The upstream repository's `tests/` (not in the published crate), over the in-memory
/// pair instead of TCP. A socket closing becomes `receivedEOF()`.
@Suite struct RepositoryTests {
    /// `connection_reset.rs`: `test_server_close`.
    @Test func serverClose() throws {
        var p = try Pair()
        try p.client.send(.text("Hello WebSocket"))
        p.clientToServer()
        #expect(try p.server.read()?.data == Array("Hello WebSocket".utf8))
        try p.server.close()  // send close to client
        p.serverToClient()
        #expect(try p.client.read()?.isClose == true)  // receive close from server
        _ = try p.client.read()  // queues and flushes the acknowledgement
        p.clientToServer()
        #expect(try p.server.read()?.isClose == true)  // receive acknowledgement
        #expect(throws: WebSocketError.connectionClosed) { try p.server.read() }
        // The server closes the socket; the client sees end of stream.
        #expect(throws: WebSocketError.connectionClosed) { try p.client.receivedEOF() }
    }

    /// `connection_reset.rs`: `test_evil_server_close`. The server drops the socket with
    /// a reset right after the close handshake; the client reports it as a normal close.
    @Test func evilServerClose() throws {
        var p = try Pair()
        try p.client.send(.text("Hello WebSocket"))
        p.clientToServer()
        #expect(try p.server.read()?.data == Array("Hello WebSocket".utf8))
        try p.server.close()
        p.serverToClient()
        #expect(try p.client.read()?.isClose == true)
        _ = try p.client.read()
        p.clientToServer()
        #expect(try p.server.read()?.isClose == true)
        #expect(throws: WebSocketError.connectionClosed) { try p.client.receivedEOF() }
    }

    /// `connection_reset.rs`: `test_client_close`.
    @Test func clientClose() throws {
        var p = try Pair()
        try p.client.send(.text("Hello WebSocket"))
        p.clientToServer()
        #expect(try p.server.read()?.data == Array("Hello WebSocket".utf8))
        try p.server.send(.text("From Server"))
        p.serverToClient()
        #expect(try p.client.read()?.data == Array("From Server".utf8))
        try p.client.close()  // send close to server
        p.clientToServer()
        #expect(try p.server.read()?.isClose == true)  // receive close from client
        #expect(throws: WebSocketError.connectionClosed) { try p.server.read() }
        p.serverToClient()  // the acknowledgement, written before the server closes
        #expect(try p.client.read()?.isClose == true)  // receive acknowledgement
        #expect(throws: WebSocketError.connectionClosed) { try p.client.receivedEOF() }
    }

    /// `no_send_after_close.rs`
    @Test func noSendAfterClose() throws {
        var p = try Pair()
        try p.server.close()
        #expect(throws: WebSocketError.sendAfterClosing) { try p.server.send(.text("Hello WebSocket")) }
        p.serverToClient()
        #expect(try p.client.read()?.isClose == true)
        #expect(throws: WebSocketError.connectionClosed) { try p.client.receivedEOF() }
    }

    /// `receive_after_init_close.rs`
    @Test func receiveAfterInitClose() throws {
        var p = try Pair()
        try p.client.send(.text("Hello WebSocket"))
        try p.server.close()  // send close to client
        p.clientToServer()
        #expect(try p.server.read()?.data == Array("Hello WebSocket".utf8))
        p.serverToClient()
        #expect(try p.client.read()?.isClose == true)
        _ = try p.client.read()
        p.clientToServer()
        #expect(try p.server.read()?.isClose == true)  // receive acknowledgement
        #expect(throws: WebSocketError.connectionClosed) { try p.server.read() }
        #expect(throws: WebSocketError.connectionClosed) { try p.client.receivedEOF() }
    }

    /// `write.rs`: `write_flush_behaviour`. Upstream counts writes and flushes against a
    /// write buffer size; sans-IO there is one output buffer, so this checks the bytes.
    @Test func writeBehaviour() throws {
        var ws = WebSocket(role: .server)
        try ws.send(.text("Send me!"))
        var out: [UInt8] = []
        #expect(ws.write(into: &out) == 10)
        for _ in 0..<100 { try ws.send(.text("Batch me!")) }
        #expect(ws.write(into: &out) == 100 * 11)
        #expect(out.count == 100 * 11 + 10)
        #expect(!ws.hasPendingOutput)
    }
}
