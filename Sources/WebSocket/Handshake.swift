// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import Base64
import HTTP
import HTTP1
import HTTPParse
import SHA1

/// The most headers a handshake head may have. The crate's `MAX_HEADERS`.
let maxHandshakeHeaders = 124

/// The `Sec-WebSocket-Accept` value for a `Sec-WebSocket-Key` (RFC 6455 section 4.2.2).
public func deriveAcceptKey(_ requestKey: some Sequence<UInt8>) -> String {
    var sha1 = SHA1()
    sha1.update(Array(requestKey))
    sha1.update(Array("258EAFA5-E914-47DA-95CA-C5AB0DC85B11".utf8))
    return Base64.encode(sha1.digest().bytes)
}

/// Parses a block of header lines ending with an empty line. The crate's `TryParse` for
/// `HeaderMap`.
public func parseHeaders(_ input: ArraySlice<UInt8>) throws(WebSocketError) -> (consumed: Int, headers: HeaderMap<HeaderValue>)? {
    let status: ParseStatus<HTTPHeaderBlock>
    do {
        status = try HTTPParser.parseHeaders(input, maxHeaders: maxHandshakeHeaders)
    } catch .tooManyHeaders {
        throw .tooManyHeaders
    } catch {
        throw .httparse(error.description)
    }
    guard case .complete(let block) = status else { return nil }
    var map = HeaderMap<HeaderValue>()
    for header in block.headers {
        do {
            _ = try map.tryAppend(try HeaderValue(bytes: header.value), for: try HeaderName(header.name))
        } catch {
            throw .httpFormat(error.description)
        }
    }
    return (block.length, map)
}

/// The server side of the opening handshake. The crate's `handshake::server`.
public enum ServerHandshake {
    /// Parses a handshake request, as the crate's `TryParse for Request`. Returns `nil`
    /// until `input` holds the whole head.
    public static func parseRequest(_ input: ArraySlice<UInt8>) throws(WebSocketError) -> (consumed: Int, request: RequestHead)? {
        let parsed: (consumed: Int, head: RequestHead)?
        do {
            parsed = try HTTP1Parser.tryParseRequest(input, maxHeaders: maxHandshakeHeaders)
        } catch .tooManyHeaders {
            throw .tooManyHeaders
        } catch .unsupportedVersion {
            throw .wrongHTTPVersion
        } catch {
            throw .httparse(error.description)
        }
        guard let (consumed, parsedHead) = parsed else { return nil }
        var head = parsedHead
        guard head.method == .get else { throw .wrongHTTPMethod }
        guard head.version >= .http11 else { throw .wrongHTTPVersion }
        head.version = .http11
        return (consumed, head)
    }

    /// Validates a handshake request and returns the 101 response with permessage-deflate,
    /// if the client offered it and `compression` can accept an offer. Pass the
    /// negotiated parameters to ``WebSocket/init(partiallyRead:role:config:deflate:)``.
    public static func response(
        for request: RequestHead, compression: DeflateConfig
    ) throws(WebSocketError) -> (response: ResponseHead, deflate: NegotiatedDeflate?) {
        var response = try response(for: request)
        guard let (negotiated, value) = try PerMessageDeflate.negotiateServer(request.headers, config: compression) else {
            return (response, nil)
        }
        do {
            _ = response.headers.append(try HeaderValue(value), for: .secWebsocketExtensions)
        } catch {
            throw .httpFormat(error.description)
        }
        return (response, negotiated)
    }

    /// Validates a handshake request and returns the 101 response. The crate's
    /// `create_response`. No extension is accepted.
    public static func response(for request: RequestHead) throws(WebSocketError) -> ResponseHead {
        guard request.method == .get else { throw .wrongHTTPMethod }
        guard request.version >= .http11 else { throw .wrongHTTPVersion }

        let connection = request.headers["Connection"].flatMap { try? $0.string() }
        let hasUpgrade = connection.map { value in
            value.split(whereSeparator: { $0 == " " || $0 == "," })
                .contains { $0.lowercased() == "upgrade" }
        } ?? false
        guard hasUpgrade else { throw .missingConnectionUpgradeHeader }

        let upgrade = request.headers["Upgrade"].flatMap { try? $0.string() }
        guard upgrade?.lowercased() == "websocket" else { throw .missingUpgradeWebSocketHeader }

        guard request.headers["Sec-WebSocket-Version"].map({ Array($0.bytes) == Array("13".utf8) }) ?? false else {
            throw .missingSecWebSocketVersionHeader
        }

        guard let key = request.headers["Sec-WebSocket-Key"] else { throw .missingSecWebSocketKey }
        guard isValidKey(key) else { throw .invalidSecWebSocketKey }

        var headers = HeaderMap<HeaderValue>()
        _ = headers.append(HeaderValue(static: "Upgrade"), for: .connection)
        _ = headers.append(HeaderValue(static: "websocket"), for: .upgrade)
        do {
            _ = headers.append(try HeaderValue(deriveAcceptKey(key.bytes)), for: .secWebsocketAccept)
        } catch {
            throw .httpFormat(error.description)
        }
        return ResponseHead(status: .switchingProtocols, version: request.version, headers: headers)
    }

    /// Appends a response head to `output`. The crate's `write_response`.
    public static func writeResponse(_ response: ResponseHead, into output: inout [UInt8]) throws(WebSocketError) {
        let version: String
        switch response.version {
        case .http09, .http10, .http11: version = response.version.description
        default: throw .wrongHTTPVersion
        }
        output.append(contentsOf: "\(version) \(response.status)\r\n".utf8)
        for (name, value) in response.headers {
            let text: String
            do { text = try value.string() } catch { throw .utf8(error.description) }
            output.append(contentsOf: "\(name): \(text)\r\n".utf8)
        }
        output.append(contentsOf: "\r\n".utf8)
    }

    /// Parses a handshake request, validates it and writes the 101 response: the crate's
    /// server handshake without a callback. Returns `nil` until `input` holds the whole
    /// head. A client must wait for the response before sending frames, so bytes after
    /// the head are an error.
    public static func accept(_ input: ArraySlice<UInt8>) throws(WebSocketError) -> (request: RequestHead, response: [UInt8])? {
        guard let (consumed, request) = try parseRequest(input) else { return nil }
        guard consumed == input.count else { throw .junkAfterRequest }
        let response = try response(for: request)
        var output: [UInt8] = []
        try writeResponse(response, into: &output)
        return (request, output)
    }

    private static func isValidKey(_ key: HeaderValue) -> Bool {
        guard key.count == 24 else { return false }
        guard let decoded = try? Base64.decode(String(decoding: key.bytes, as: UTF8.self)) else { return false }
        return decoded.count == 16
    }
}

/// The client side of the opening handshake. The crate's `handshake::client`.
public struct ClientHandshake: Sendable {
    /// The request bytes to send.
    public let request: [UInt8]
    /// The `Sec-WebSocket-Accept` value the server must answer with.
    public let acceptKey: String
    /// The subprotocols the client asked for, if any.
    public let subprotocols: [String]?

    /// Checks `request` and formats it. The crate's `ClientHandshake::start`.
    public init(request: RequestHead) throws(WebSocketError) {
        guard request.method == .get else { throw .wrongHTTPMethod }
        guard request.version >= .http11 else { throw .wrongHTTPVersion }
        // Only ws and wss are supported.
        _ = try uriMode(request.uri)
        subprotocols = try Self.subprotocols(of: request)
        let (bytes, key) = try Self.generateRequest(request)
        self.request = bytes
        acceptKey = deriveAcceptKey(key.utf8)
    }

    /// A random `Sec-WebSocket-Key`: 16 random bytes in base64.
    public static func generateKey() -> String {
        var rng = SystemRandomNumberGenerator()
        let a = rng.next() as UInt64
        let b = rng.next() as UInt64
        var bytes: [UInt8] = []
        for shift in stride(from: 0, to: 64, by: 8) { bytes.append(UInt8(truncatingIfNeeded: a >> UInt64(shift))) }
        for shift in stride(from: 0, to: 64, by: 8) { bytes.append(UInt8(truncatingIfNeeded: b >> UInt64(shift))) }
        return Base64.encode(bytes)
    }

    /// Formats `request` as handshake bytes and returns them with its key. The crate's
    /// `generate_request`.
    public static func generateRequest(_ request: RequestHead) throws(WebSocketError) -> (bytes: [UInt8], key: String) {
        guard let pathAndQuery = request.uri.pathAndQuery else { throw .noPathOrQuery }
        let version: String
        switch request.version {
        case .http09, .http10, .http11: version = request.version.description
        default: throw .wrongHTTPVersion
        }
        var out = Array("GET \(pathAndQuery) \(version)\r\n".utf8)

        // Headers that must be present in a correct request, written with this casing
        // because some servers compare header names case-sensitively.
        let required = ["Host", "Connection", "Upgrade", "Sec-WebSocket-Version", "Sec-WebSocket-Key"]
        guard let keyValue = request.headers["Sec-WebSocket-Key"] else { throw .invalidHeader("sec-websocket-key") }
        let key: String
        do { key = try keyValue.string() } catch { throw .utf8(error.description) }

        var headers = request.headers
        for name in required {
            guard let headerName = try? HeaderName(name), let value = headers.remove(headerName) else {
                throw .invalidHeader(name.lowercased())
            }
            let text: String
            do {
                text = try value.string()
            } catch {
                throw .utf8("\(error) for header name '\(name)' with value: \(value.debugDescription)")
            }
            out.append(contentsOf: "\(name): \(text)\r\n".utf8)
        }

        for (headerName, value) in headers {
            var name = headerName.description
            // A required header that appears again makes the request invalid.
            if required.contains(where: { $0.lowercased() == name }) { throw .invalidHeader(name) }
            if name == "sec-websocket-protocol" { name = "Sec-WebSocket-Protocol" }
            if name == "origin" { name = "Origin" }
            // Raw bytes: header values are octets, not necessarily UTF-8.
            out.append(contentsOf: name.utf8)
            out.append(contentsOf: ": ".utf8)
            out.append(contentsOf: value.bytes)
            out.append(contentsOf: "\r\n".utf8)
        }
        out.append(contentsOf: "\r\n".utf8)
        return (out, key)
    }

    /// Parses the server's response head. Returns `nil` until `input` holds it all; bytes
    /// after it are the first frames.
    public static func parseResponse(_ input: ArraySlice<UInt8>) throws(WebSocketError) -> (consumed: Int, response: ResponseHead)? {
        let parsed: (consumed: Int, head: ResponseHead)?
        do {
            parsed = try HTTP1Parser.tryParseResponse(input, maxHeaders: maxHandshakeHeaders)
        } catch .tooManyHeaders {
            throw .tooManyHeaders
        } catch .unsupportedVersion {
            throw .wrongHTTPVersion
        } catch {
            throw .httparse(error.description)
        }
        guard let (consumed, parsedHead) = parsed else { return nil }
        var head = parsedHead
        guard head.version >= .http11 else { throw .wrongHTTPVersion }
        head.version = .http11
        return (consumed, head)
    }

    /// Checks the server's response (RFC 6455 section 4.1). The crate's `verify_response`.
    public func verify(_ response: ResponseHead) throws(WebSocketError) {
        // 1. A status other than 101 is handled per HTTP.
        guard response.status == .switchingProtocols else { throw .http(response) }
        let headers = response.headers
        // 2. Upgrade must be "websocket".
        guard headers["Upgrade"].flatMap({ try? $0.string() })?.lowercased() == "websocket" else {
            throw .missingUpgradeWebSocketHeader
        }
        // 3. Connection must be "Upgrade".
        guard headers["Connection"].flatMap({ try? $0.string() })?.lowercased() == "upgrade" else {
            throw .missingConnectionUpgradeHeader
        }
        // 4. Sec-WebSocket-Accept must match.
        guard headers["Sec-WebSocket-Accept"].map({ Array($0.bytes) == Array(acceptKey.utf8) }) ?? false else {
            throw .secWebSocketAcceptKeyMismatch
        }
        // 6. A subprotocol the client did not ask for fails the connection.
        let returned = headers["Sec-WebSocket-Protocol"]
        if returned == nil && subprotocols != nil { throw .noSubProtocol }
        if returned != nil && subprotocols == nil { throw .serverSentSubProtocolNoneRequested }
        if let returned, let subprotocols {
            let text: String
            do { text = try returned.string() } catch { throw .utf8(error.description) }
            if !subprotocols.contains(text) { throw .invalidSubProtocol }
        }
    }

    private static func subprotocols(of request: RequestHead) throws(WebSocketError) -> [String]? {
        guard let value = request.headers["Sec-WebSocket-Protocol"] else { return nil }
        let text: String
        do { text = try value.string() } catch { throw .utf8(error.description) }
        return text.split(separator: ",", omittingEmptySubsequences: false)
            .map { String($0).trimmingASCIIWhitespace() }
    }
}

/// Whether a URI is plain (`ws`) or TLS (`wss`). The crate's `client::Mode`.
public enum Mode: Sendable, Hashable {
    case plain
    case tls
}

/// The connection mode a URI asks for. The crate's `uri_mode`.
public func uriMode(_ uri: URI) throws(WebSocketError) -> Mode {
    switch uri.scheme?.rawValue {
    case "ws": .plain
    case "wss": .tls
    default: throw .unsupportedURLScheme
    }
}

/// Builds a handshake request with extra headers and subprotocols. The crate's
/// `ClientRequestBuilder`.
public struct ClientRequestBuilder: Sendable {
    /// The WebSocket URI.
    public var uri: URI
    /// Headers added after the required ones.
    public var additionalHeaders: [(String, String)] = []
    /// Subprotocols to offer, sent as one `Sec-WebSocket-Protocol` header.
    public var subprotocols: [String] = []

    public init(uri: URI) { self.uri = uri }

    /// Adds a header.
    public func withHeader(_ name: String, _ value: String) -> ClientRequestBuilder {
        var copy = self
        copy.additionalHeaders.append((name, value))
        return copy
    }

    /// Offers a subprotocol.
    public func withSubprotocol(_ subprotocol: String) -> ClientRequestBuilder {
        var copy = self
        copy.subprotocols.append(subprotocol)
        return copy
    }

    /// The request head.
    public func request() throws(WebSocketError) -> RequestHead {
        var request = try clientRequest(uri)
        do {
            for (name, value) in additionalHeaders {
                _ = request.headers.append(try HeaderValue(value), for: try HeaderName(name))
            }
            if !subprotocols.isEmpty {
                _ = request.headers.append(
                    try HeaderValue(subprotocols.joined(separator: ", ")), for: .secWebsocketProtocol)
            }
        } catch {
            throw .httpFormat(error.description)
        }
        return request
    }
}

/// A handshake request for a `ws://` or `wss://` URI string, with a fresh key. The
/// crate's `IntoClientRequest for &str`.
public func clientRequest(_ uri: String) throws(WebSocketError) -> RequestHead {
    let parsed: URI
    do { parsed = try URI(uri) } catch { throw .httpFormat(error.description) }
    return try clientRequest(parsed)
}

/// A handshake request for a URI, with a fresh key. The crate's `IntoClientRequest for Uri`.
public func clientRequest(_ uri: URI) throws(WebSocketError) -> RequestHead {
    guard let authority = uri.authority?.rawValue else { throw .noHostName }
    let host = authority.lastIndex(of: "@").map { String(authority[authority.index(after: $0)...]) } ?? authority
    guard !host.isEmpty else { throw .emptyHostName }
    var headers = HeaderMap<HeaderValue>()
    do {
        _ = headers.append(try HeaderValue(host), for: .host)
        _ = headers.append(HeaderValue(static: "Upgrade"), for: .connection)
        _ = headers.append(HeaderValue(static: "websocket"), for: .upgrade)
        _ = headers.append(HeaderValue(static: "13"), for: .secWebsocketVersion)
        _ = headers.append(try HeaderValue(ClientHandshake.generateKey()), for: .secWebsocketKey)
    } catch {
        throw .httpFormat(error.description)
    }
    return RequestHead(method: .get, uri: uri, version: .http11, headers: headers)
}

extension StringProtocol {
    func trimmingASCIIWhitespace() -> String {
        let bytes = Array(utf8)
        var start = 0
        var end = bytes.count
        while start < end && (bytes[start] == 0x20 || bytes[start] == 0x09) { start += 1 }
        while end > start && (bytes[end - 1] == 0x20 || bytes[end - 1] == 0x09) { end -= 1 }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }
}
