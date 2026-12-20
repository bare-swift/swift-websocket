// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import HTTP

/// Errors from this package. The crate's `Error`, `CapacityError`, `ProtocolError`,
/// `SubProtocolError` and `UrlError`, flattened into one enum (RFC-0001).
///
/// Not frozen: new cases may be added in a minor release, so a `switch` over it needs a
/// `default:` case.
public enum WebSocketError: Error, Sendable, Equatable, CustomStringConvertible {
    // MARK: Connection

    /// The close handshake has finished. Not a failure: write any pending output, then
    /// close the socket.
    case connectionClosed
    /// The connection was already closed; reading or writing again is a programming error.
    case alreadyClosed

    // MARK: Capacity

    /// A handshake head has too many headers.
    case tooManyHeaders
    /// A frame or message is larger than the configured limit.
    case messageTooLong(size: Int, maxSize: Int)

    // MARK: Data

    /// Invalid UTF-8 in a text message, a close reason or a header value.
    case utf8(String)
    /// The server answered the handshake with something other than 101.
    case http(ResponseHead)
    /// A malformed HTTP head or value.
    case httpFormat(String)

    // MARK: Handshake

    /// The handshake request does not use GET.
    case wrongHTTPMethod
    /// The handshake uses HTTP older than 1.1.
    case wrongHTTPVersion
    /// No `Connection: upgrade` header.
    case missingConnectionUpgradeHeader
    /// No `Upgrade: websocket` header.
    case missingUpgradeWebSocketHeader
    /// No `Sec-WebSocket-Version: 13` header.
    case missingSecWebSocketVersionHeader
    /// No `Sec-WebSocket-Key` header.
    case missingSecWebSocketKey
    /// The `Sec-WebSocket-Key` is not 16 bytes in base64.
    case invalidSecWebSocketKey
    /// The `Sec-WebSocket-Accept` header is missing or wrong.
    case secWebSocketAcceptKeyMismatch
    /// The server sent a subprotocol, but the client asked for none.
    case serverSentSubProtocolNoneRequested
    /// The server sent a subprotocol the client did not ask for.
    case invalidSubProtocol
    /// The client asked for subprotocols, but the server chose none.
    case noSubProtocol
    /// The client sent bytes after its handshake request, before the response.
    case junkAfterRequest
    /// A header the request needs is missing, duplicated or wrong.
    case invalidHeader(String)
    /// An httparse error other than too many headers.
    case httparse(String)

    // MARK: Protocol

    /// Sending after a close frame was sent.
    case sendAfterClosing
    /// The peer sent a frame after its close frame.
    case receivedAfterClosing
    /// A reserved bit is set and no extension defines it.
    case nonZeroReservedBits
    /// A server received an unmasked frame.
    case unmaskedFrameFromClient
    /// A client received a masked frame.
    case maskedFrameFromServer
    /// A control frame was fragmented.
    case fragmentedControlFrame
    /// A control frame's payload is over 125 bytes.
    case controlFrameTooBig
    /// A reserved control opcode.
    case unknownControlFrameType(UInt8)
    /// A reserved data opcode.
    case unknownDataFrameType(UInt8)
    /// A continuation frame with no message to continue.
    case unexpectedContinueFrame
    /// A new data frame while a fragmented message was still open.
    case expectedFragment(DataOpCode)
    /// The connection ended without a close handshake.
    case resetWithoutClosingHandshake
    /// An opcode in the reserved range.
    case invalidOpcode(UInt8)
    /// A compressed message could not be decompressed (permessage-deflate).
    case compression(String)
    /// The permessage-deflate offer or answer is malformed.
    case extensionNegotiation(String)
    /// A close frame with a one-byte payload.
    case invalidCloseSequence

    // MARK: URL

    /// The URL scheme is not `ws` or `wss`.
    case unsupportedURLScheme
    /// The URL has no host.
    case noHostName
    /// The URL's host is empty.
    case emptyHostName
    /// The URL has no path or query.
    case noPathOrQuery

    public var description: String {
        switch self {
        case .connectionClosed: "Connection closed normally"
        case .alreadyClosed: "Trying to work with closed connection"
        case .tooManyHeaders: "Space limit exceeded: Too many headers"
        case .messageTooLong(let size, let max): "Space limit exceeded: Message too long: \(size) > \(max)"
        case .utf8(let s): "UTF-8 encoding error: \(s)"
        case .http(let r): "HTTP error: \(r.status)"
        case .httpFormat(let s): "HTTP format error: \(s)"
        case .wrongHTTPMethod: "WebSocket protocol error: Unsupported HTTP method used - only GET is allowed"
        case .wrongHTTPVersion: "WebSocket protocol error: HTTP version must be 1.1 or higher"
        case .missingConnectionUpgradeHeader: "WebSocket protocol error: No \"Connection: upgrade\" header"
        case .missingUpgradeWebSocketHeader: "WebSocket protocol error: No \"Upgrade: websocket\" header"
        case .missingSecWebSocketVersionHeader: "WebSocket protocol error: No \"Sec-WebSocket-Version: 13\" header"
        case .missingSecWebSocketKey: "WebSocket protocol error: No \"Sec-WebSocket-Key\" header"
        case .invalidSecWebSocketKey: "WebSocket protocol error: Invalid \"Sec-WebSocket-Key\" header value"
        case .secWebSocketAcceptKeyMismatch: "WebSocket protocol error: Key mismatch in \"Sec-WebSocket-Accept\" header"
        case .serverSentSubProtocolNoneRequested:
            "WebSocket protocol error: SubProtocol error: Server sent a subprotocol but none was requested"
        case .invalidSubProtocol: "WebSocket protocol error: SubProtocol error: Server sent an invalid subprotocol"
        case .noSubProtocol: "WebSocket protocol error: SubProtocol error: Server sent no subprotocol"
        case .junkAfterRequest: "WebSocket protocol error: Junk after client request"
        case .invalidHeader(let h): "WebSocket protocol error: Missing, duplicated or incorrect header \(h)"
        case .httparse(let s): "WebSocket protocol error: httparse error: \(s)"
        case .sendAfterClosing: "WebSocket protocol error: Sending after closing is not allowed"
        case .receivedAfterClosing: "WebSocket protocol error: Remote sent after having closed"
        case .compression(let s): "Error when inflating: `\(s)`"
        case .extensionNegotiation(let s): "Failed to negotiate: `\(s)`"
        case .nonZeroReservedBits: "WebSocket protocol error: Reserved bits are non-zero"
        case .unmaskedFrameFromClient: "WebSocket protocol error: Received an unmasked frame from client"
        case .maskedFrameFromServer: "WebSocket protocol error: Received a masked frame from server"
        case .fragmentedControlFrame: "WebSocket protocol error: Fragmented control frame"
        case .controlFrameTooBig:
            "WebSocket protocol error: Control frame too big (payload must be 125 bytes or less)"
        case .unknownControlFrameType(let i): "WebSocket protocol error: Unknown control frame type: \(i)"
        case .unknownDataFrameType(let i): "WebSocket protocol error: Unknown data frame type: \(i)"
        case .unexpectedContinueFrame: "WebSocket protocol error: Continue frame but nothing to continue"
        case .expectedFragment(let d): "WebSocket protocol error: While waiting for more fragments received: \(d)"
        case .resetWithoutClosingHandshake: "WebSocket protocol error: Connection reset without closing handshake"
        case .invalidOpcode(let i): "WebSocket protocol error: Encountered invalid opcode: \(i)"
        case .invalidCloseSequence: "WebSocket protocol error: Invalid close sequence"
        case .unsupportedURLScheme: "URL error: URL scheme not supported"
        case .noHostName: "URL error: No host name in the URL"
        case .emptyHostName: "URL error: URL contains empty host name"
        case .noPathOrQuery: "URL error: No path/query in URL"
        }
    }
}
