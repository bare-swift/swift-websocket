// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

/// A WebSocket message. The crate's `Message`.
public enum Message: Sendable, Hashable, CustomStringConvertible {
    /// A text message, valid UTF-8.
    case text(String)
    /// A binary message.
    case binary([UInt8])
    /// A ping, with up to 125 bytes of payload. Received pings are answered for you.
    case ping([UInt8])
    /// A pong, with up to 125 bytes of payload.
    case pong([UInt8])
    /// A close message, with an optional code and reason.
    case close(CloseFrame?)
    /// A raw frame, sent as it is. Received messages are never raw frames.
    case frame(Frame)

    /// A text message.
    public init(_ string: String) { self = .text(string) }

    /// A binary message.
    public init(_ bytes: some Sequence<UInt8>) { self = .binary(Array(bytes)) }

    public var isText: Bool { if case .text = self { true } else { false } }
    public var isBinary: Bool { if case .binary = self { true } else { false } }
    public var isPing: Bool { if case .ping = self { true } else { false } }
    public var isPong: Bool { if case .pong = self { true } else { false } }
    public var isClose: Bool { if case .close = self { true } else { false } }

    /// The payload length in bytes. For a close message, the reason's length.
    public var count: Int {
        switch self {
        case .text(let s): s.utf8.count
        case .binary(let d), .ping(let d), .pong(let d): d.count
        case .close(let c): c?.reason.utf8.count ?? 0
        case .frame(let f): f.count
        }
    }

    /// Whether ``count`` is zero.
    public var isEmpty: Bool { count == 0 }

    /// The payload bytes. For a close message, the reason's bytes.
    public var data: [UInt8] {
        switch self {
        case .text(let s): Array(s.utf8)
        case .binary(let d), .ping(let d), .pong(let d): d
        case .close(nil): []
        case .close(let c?): Array(c.reason.utf8)
        case .frame(let f): f.payload
        }
    }

    /// The payload as text, if it is valid UTF-8. For a close message, the reason.
    public func text() throws(WebSocketError) -> String {
        switch self {
        case .text(let s): s
        case .binary(let d), .ping(let d), .pong(let d): try UTF8Check.string(d[...])
        case .close(nil): ""
        case .close(let c?): c.reason
        case .frame(let f): try f.text()
        }
    }

    /// The text, or `Binary Data<length=N>` if the payload is not UTF-8.
    public var description: String {
        if let s = try? text() { s } else { "Binary Data<length=\(count)>" }
    }
}

/// A message whose frames have not all arrived. The crate's `IncompleteMessage`.
struct IncompleteMessage: Sendable {
    enum Collector: Sendable {
        case text(StringCollector)
        case binary([UInt8])
    }

    var collector: Collector

    init(_ type: MessageType) {
        switch type {
        case .text: collector = .text(StringCollector())
        case .binary: collector = .binary([])
        }
    }

    var count: Int {
        switch collector {
        case .text(let t): t.count
        case .binary(let b): b.count
        }
    }

    mutating func extend(_ tail: ArraySlice<UInt8>, sizeLimit: Int?) throws(WebSocketError) {
        // Always have a limit, so adding two sizes can never overflow.
        let maxSize = sizeLimit ?? Int.max
        let mySize = count
        let portion = tail.count
        if mySize > maxSize || portion > maxSize - mySize {
            throw .messageTooLong(size: mySize + portion, maxSize: maxSize)
        }
        switch collector {
        case .binary(var b):
            collector = .binary([])
            b.append(contentsOf: tail)
            collector = .binary(b)
        case .text(var t):
            collector = .binary([])
            defer { collector = .text(t) }
            try t.extend(tail)
        }
    }

    func complete() throws(WebSocketError) -> Message {
        switch collector {
        case .binary(let b): .binary(b)
        case .text(let t): .text(try t.string())
        }
    }
}

enum MessageType {
    case text
    case binary
}
