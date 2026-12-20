// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import Bytes
import Deflate
import HTTP

/// What an endpoint offers or accepts for permessage-deflate (RFC 7692). The crate's
/// `DeflateConfig` (`ratchet_deflate` 1.2.1).
public struct DeflateConfig: Sendable, Hashable {
    /// The largest window, as a power of two (8–15), for messages the server sends.
    public var serverMaxWindowBits: Int
    /// The largest window, as a power of two (8–15), for messages the client sends.
    public var clientMaxWindowBits: Int
    /// A client asks the server to compress each message on its own (RFC 7692 § 7.1.1.1).
    public var requestServerNoContextTakeover: Bool
    /// A client asks itself, or a server asks the client, to compress each message on its own
    /// (RFC 7692 § 7.1.1.2).
    public var requestClientNoContextTakeover: Bool
    /// Whether to accept a peer's request for no context takeover.
    public var acceptNoContextTakeover: Bool
    /// How hard to compress.
    public var level: Deflate.Encoder.Level

    /// The crate's defaults: 15-bit windows, both no-context-takeover requests, accepted,
    /// and fast compression.
    public init(
        serverMaxWindowBits: Int = 15,
        clientMaxWindowBits: Int = 15,
        requestServerNoContextTakeover: Bool = true,
        requestClientNoContextTakeover: Bool = true,
        acceptNoContextTakeover: Bool = true,
        level: Deflate.Encoder.Level = .fast
    ) {
        self.serverMaxWindowBits = Self.clamp(serverMaxWindowBits)
        self.clientMaxWindowBits = Self.clamp(clientMaxWindowBits)
        self.requestServerNoContextTakeover = requestServerNoContextTakeover
        self.requestClientNoContextTakeover = requestClientNoContextTakeover
        self.acceptNoContextTakeover = acceptNoContextTakeover
        self.level = level
    }

    static func clamp(_ bits: Int) -> Int { max(8, min(15, bits)) }

    /// The client's `Sec-WebSocket-Extensions` offer. The crate's `apply_headers`.
    public var offer: String {
        var value = "permessage-deflate"
        if clientMaxWindowBits < 15 {
            value += "; client_max_window_bits=\(clientMaxWindowBits)"
            value += "; server_max_window_bits=\(serverMaxWindowBits)"
        } else {
            value += "; client_max_window_bits"
        }
        if requestServerNoContextTakeover { value += "; server_no_context_takeover" }
        if requestClientNoContextTakeover { value += "; client_no_context_takeover" }
        return value
    }
}

/// The parameters both ends agreed on. The crate's `InitialisedDeflateConfig`.
public struct NegotiatedDeflate: Sendable, Hashable {
    /// The window for messages the server sends.
    public var serverMaxWindowBits: Int
    /// The window for messages the client sends.
    public var clientMaxWindowBits: Int
    /// Whether this end's compressor starts afresh for each message.
    public var compressReset: Bool
    /// Whether this end's decompressor starts afresh for each message.
    public var decompressReset: Bool
    /// How hard to compress.
    public var level: Deflate.Encoder.Level

    public init(
        serverMaxWindowBits: Int = 15, clientMaxWindowBits: Int = 15, compressReset: Bool = false,
        decompressReset: Bool = false, level: Deflate.Encoder.Level = .fast
    ) {
        self.serverMaxWindowBits = serverMaxWindowBits
        self.clientMaxWindowBits = clientMaxWindowBits
        self.compressReset = compressReset
        self.decompressReset = decompressReset
        self.level = level
    }

    init(_ config: DeflateConfig) {
        self.init(
            serverMaxWindowBits: config.serverMaxWindowBits, clientMaxWindowBits: config.clientMaxWindowBits,
            compressReset: false, decompressReset: false, level: config.level)
    }
}

/// Negotiation of permessage-deflate (RFC 7692 § 5): the crate's `handshake` module.
public enum PerMessageDeflate {
    static let name = "permessage-deflate"
    static let serverMaxBits = "server_max_window_bits"
    static let clientMaxBits = "client_max_window_bits"
    static let serverNoTakeover = "server_no_context_takeover"
    static let clientNoTakeover = "client_no_context_takeover"
    static let errTakeover = "The client requires context takeover"
    static let unknownParam = "Unknown permessage-deflate parameter"
    static let duplicateParam = "Duplicate permessage-deflate parameter"

    /// The server side. The crate's `on_request`: tries each offer in
    /// `Sec-WebSocket-Extensions`, in order, and accepts the first it can satisfy. Returns the
    /// agreed parameters and the response header value, or `nil` if no offer can be accepted.
    /// Throws for a malformed offer.
    ///
    /// Unlike the crate, an accepted `server_max_window_bits` is echoed in the response, as
    /// RFC 7692 § 7.1.2.1 requires.
    public static func negotiateServer(
        _ headers: HeaderMap<HeaderValue>, config: DeflateConfig
    ) throws(WebSocketError) -> (NegotiatedDeflate, String)? {
        for value in headers.values(for: .secWebsocketExtensions) {
            let text: String
            do { text = try value.string() } catch {
                throw .extensionNegotiation("Failed to parse extension parameter: \(error)")
            }
            for part in text.split(separator: ",", omittingEmptySubsequences: false) {
                if let accepted = try validateOffer(part, config: config) { return accepted }
            }
        }
        return nil
    }

    /// One offer: `nil` if it cannot be accepted. The crate's `validate_request_header`.
    static func validateOffer(
        _ offer: Substring, config: DeflateConfig
    ) throws(WebSocketError) -> (NegotiatedDeflate, String)? {
        var params = offer.split(separator: ";", omittingEmptySubsequences: false).makeIterator()
        guard let first = params.next(), first.trimmingASCIIWhitespace().lowercased() == name else { return nil }
        var response = name
        var seen: Set<String> = []
        var negotiated = NegotiatedDeflate(config)

        while let raw = params.next() {
            let param = raw.trimmingASCIIWhitespace().lowercased()
            switch param {
            case serverNoTakeover:
                try check(serverNoTakeover, &seen)
                if config.acceptNoContextTakeover {
                    negotiated.compressReset = true
                    response += "; \(serverNoTakeover)"
                }
            case clientNoTakeover:
                try check(clientNoTakeover, &seen)
                negotiated.decompressReset = true
                response += "; \(clientNoTakeover)"
            case _ where param.hasPrefix(serverMaxBits):
                try check(serverMaxBits, &seen)
                // If the client sends server_max_window_bits, it must have a value.
                guard let value = parameterValue(param) else { throw .extensionNegotiation(invalidMaxWindowBits) }
                guard let bits = try parseWindow(value, max: config.serverMaxWindowBits) else { return nil }
                negotiated.serverMaxWindowBits = bits
                response += "; \(serverMaxBits)=\(bits)"
            case _ where param.hasPrefix(clientMaxBits):
                try check(clientMaxBits, &seen)
                // Without a value, the client can receive any window up to 32 KiB.
                if let value = parameterValue(param) {
                    guard let bits = try parseWindow(value, max: config.clientMaxWindowBits) else { return nil }
                    negotiated.clientMaxWindowBits = bits
                    response += "; \(clientMaxBits)=\(bits)"
                }
            default:
                throw .extensionNegotiation("\(unknownParam): \(param)")
            }
        }
        return (negotiated, response)
    }

    /// The client side. The crate's `on_response`: reads the server's answer to an offer
    /// made with `config`. Returns `nil` if the server did not accept permessage-deflate.
    public static func negotiateClient(
        _ headers: HeaderMap<HeaderValue>, config: DeflateConfig
    ) throws(WebSocketError) -> NegotiatedDeflate? {
        var seen: Set<String> = []
        var enabled = false
        var negotiated = NegotiatedDeflate(config)

        for value in headers.values(for: .secWebsocketExtensions) {
            let text: String
            do { text = try value.string() } catch {
                throw .extensionNegotiation("Failed to parse extension parameter: \(error)")
            }
            var params = text.split(separator: ";", omittingEmptySubsequences: false).makeIterator()
            if let first = params.next() {
                guard first.trimmingASCIIWhitespace().lowercased() == name else { return nil }
                try check(name, &seen)
                enabled = true
            }
            while let raw = params.next() {
                let param = raw.trimmingASCIIWhitespace().lowercased()
                switch param {
                case serverNoTakeover:
                    try check(serverNoTakeover, &seen)
                    negotiated.decompressReset = true
                case clientNoTakeover:
                    try check(clientNoTakeover, &seen)
                    guard config.acceptNoContextTakeover else { throw .extensionNegotiation(errTakeover) }
                    negotiated.compressReset = true
                case _ where param.hasPrefix(serverMaxBits):
                    try check(serverMaxBits, &seen)
                    guard let value = parameterValue(param) else { throw .extensionNegotiation(invalidMaxWindowBits) }
                    guard let bits = try parseWindow(value, max: negotiated.serverMaxWindowBits) else { return nil }
                    negotiated.serverMaxWindowBits = bits
                case _ where param.hasPrefix(clientMaxBits):
                    try check(clientMaxBits, &seen)
                    if let value = parameterValue(param) {
                        guard let bits = try parseWindow(value, max: negotiated.clientMaxWindowBits) else { return nil }
                        negotiated.clientMaxWindowBits = bits
                    }
                default:
                    throw .extensionNegotiation("\(unknownParam): \(param)")
                }
            }
        }
        return enabled ? negotiated : nil
    }

    static let invalidMaxWindowBits = "Peer sent an invalid maximum window bits parameter"

    /// The crate's `check_param`: a parameter may appear once.
    static func check(_ name: String, _ seen: inout Set<String>) throws(WebSocketError) {
        guard seen.insert(name).inserted else { throw .extensionNegotiation("\(duplicateParam): \(name)") }
    }

    /// The text after the first `=`, if any.
    static func parameterValue(_ param: String) -> Substring? {
        guard let equals = param.firstIndex(of: "=") else { return nil }
        let rest = param[param.index(after: equals)...]
        return rest.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first
    }

    /// The crate's `parse_window_parameter`: `nil` if the value is outside 8...`max` (the
    /// offer cannot be accepted), and an error if it is not a number.
    static func parseWindow(_ value: Substring, max: Int) throws(WebSocketError) -> Int? {
        let text = value.filter { $0 != "\"" }.trimmingASCIIWhitespace()
        guard let bits = UInt8(text) else { throw .extensionNegotiation(invalidMaxWindowBits) }
        return (8...max).contains(Int(bits)) ? Int(bits) : nil
    }
}

/// The compressor and decompressor of one connection. The crate's `Deflate`.
struct DeflateState: Sendable {
    static let trailer: [UInt8] = [0x00, 0x00, 0xFF, 0xFF]

    let parameters: NegotiatedDeflate
    private var encoder: Deflate.Streaming.Encoder
    private var decoder: Deflate.Streaming.Decoder

    init(_ parameters: NegotiatedDeflate, role: Role, maxMessageSize: Int?) {
        self.parameters = parameters
        let (sendBits, _) = role == .server
            ? (parameters.serverMaxWindowBits, parameters.clientMaxWindowBits)
            : (parameters.clientMaxWindowBits, parameters.serverMaxWindowBits)
        // With context takeover, matches may reach into earlier messages (swift-deflate 0.8,
        // RFC-0053). Without it, each message is compressed on its own.
        encoder = Deflate.Streaming.Encoder(
            level: parameters.level, windowBits: sendBits, matchAcrossChunks: !parameters.compressReset)
        // The decoder keeps a 32 KiB window whatever the peer's window bits: a peer that
        // uses less only ever refers back less far.
        decoder = Deflate.Streaming.Decoder(maxOutput: maxMessageSize ?? Int.max)
    }

    /// Compresses one message's payload. The crate's `DeflateEncoder::encode`, which strips
    /// the sync flush trailer (RFC 7692 § 7.2.1). One `update` per message, so without context
    /// takeover no match crosses into an earlier message.
    mutating func compress(_ payload: [UInt8]) -> [UInt8] {
        encoder.update(Bytes(payload))
        var output = Array(encoder.syncFlush().storage)
        output.removeLast(Self.trailer.count)
        return output
    }

    /// Decompresses one message's payload. The crate's `DeflateDecoder::decode`, which
    /// appends the trailer back first (RFC 7692 § 7.2.2).
    mutating func decompress(_ payload: [UInt8], maxSize: Int?) throws(WebSocketError) -> [UInt8] {
        decoder.update(Bytes(payload + Self.trailer))
        let output: Bytes
        do {
            output = try decoder.drain()
        } catch .outputTooLarge {
            let limit = maxSize ?? Int.max
            throw .messageTooLong(size: limit == Int.max ? limit : limit + 1, maxSize: limit)
        } catch {
            throw .compression("\(error)")
        }
        if parameters.decompressReset { decoder.reset() }
        return Array(output.storage)
    }
}
