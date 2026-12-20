// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

/// A frame's opcode: data or control. The crate's `protocol::frame::coding::OpCode`.
public enum OpCode: Sendable, Hashable, CustomStringConvertible {
    /// A data frame.
    case data(DataOpCode)
    /// A control frame.
    case control(ControlOpCode)

    /// Decodes the low four bits of a frame's first byte.
    ///
    /// - Precondition: `byte` is at most 15.
    public init(_ byte: UInt8) {
        switch byte {
        case 0: self = .data(.continue)
        case 1: self = .data(.text)
        case 2: self = .data(.binary)
        case 3...7: self = .data(.reserved(byte))
        case 8: self = .control(.close)
        case 9: self = .control(.ping)
        case 10: self = .control(.pong)
        case 11...15: self = .control(.reserved(byte))
        default: preconditionFailure("OpCode out of range: \(byte)")
        }
    }

    public var description: String {
        switch self {
        case .data(let d): d.description
        case .control(let c): c.description
        }
    }
}

extension UInt8 {
    /// The wire value of `opcode`.
    public init(_ opcode: OpCode) {
        switch opcode {
        case .data(.continue): self = 0
        case .data(.text): self = 1
        case .data(.binary): self = 2
        case .data(.reserved(let i)): self = i
        case .control(.close): self = 8
        case .control(.ping): self = 9
        case .control(.pong): self = 10
        case .control(.reserved(let i)): self = i
        }
    }
}

/// Data opcodes.
public enum DataOpCode: Sendable, Hashable, CustomStringConvertible {
    /// 0x0: continues a fragmented message.
    case `continue`
    /// 0x1: a text frame.
    case text
    /// 0x2: a binary frame.
    case binary
    /// 0x3–0x7: reserved.
    case reserved(UInt8)

    public var description: String {
        switch self {
        case .continue: "CONTINUE"
        case .text: "TEXT"
        case .binary: "BINARY"
        case .reserved(let x): "RESERVED_DATA_\(x)"
        }
    }
}

/// Control opcodes.
public enum ControlOpCode: Sendable, Hashable, CustomStringConvertible {
    /// 0x8: close.
    case close
    /// 0x9: ping.
    case ping
    /// 0xA: pong.
    case pong
    /// 0xB–0xF: reserved.
    case reserved(UInt8)

    public var description: String {
        switch self {
        case .close: "CLOSE"
        case .ping: "PING"
        case .pong: "PONG"
        case .reserved(let x): "RESERVED_CONTROL_\(x)"
        }
    }
}

/// A close status code (RFC 6455 section 7.4).
public enum CloseCode: Sendable, Hashable, CustomStringConvertible {
    /// 1000: the purpose of the connection was fulfilled.
    case normal
    /// 1001: an endpoint is going away, such as a server shutting down.
    case away
    /// 1002: a protocol error.
    case `protocol`
    /// 1003: a data type the endpoint cannot accept.
    case unsupported
    /// 1005: no status code was present. Never sent in a close frame.
    case status
    /// 1006: the connection closed without a close frame. Never sent in a close frame.
    case abnormal
    /// 1007: data inconsistent with the message type, such as invalid UTF-8 in text.
    case invalid
    /// 1008: a message that violates the endpoint's policy.
    case policy
    /// 1009: a message too big to process.
    case size
    /// 1010: the client expected an extension the server did not negotiate.
    case `extension`
    /// 1011: the server hit an unexpected condition.
    case error
    /// 1012: the server is restarting.
    case restart
    /// 1013: the server is overloaded; try again later.
    case again
    /// 1015: the TLS handshake failed. Never sent in a close frame.
    case tls
    /// 1016–2999: reserved for future versions of the protocol.
    case reserved(UInt16)
    /// 3000–3999: registered with IANA.
    case iana(UInt16)
    /// 4000–4999: for private use by libraries and applications.
    case library(UInt16)
    /// Any other value, not allowed on the wire.
    case bad(UInt16)

    /// Decodes a close code.
    public init(_ code: UInt16) {
        switch code {
        case 1000: self = .normal
        case 1001: self = .away
        case 1002: self = .protocol
        case 1003: self = .unsupported
        case 1005: self = .status
        case 1006: self = .abnormal
        case 1007: self = .invalid
        case 1008: self = .policy
        case 1009: self = .size
        case 1010: self = .extension
        case 1011: self = .error
        case 1012: self = .restart
        case 1013: self = .again
        case 1015: self = .tls
        case 1...999: self = .bad(code)
        case 1016...2999: self = .reserved(code)
        case 3000...3999: self = .iana(code)
        case 4000...4999: self = .library(code)
        default: self = .bad(code)
        }
    }

    /// The wire value.
    public var code: UInt16 {
        switch self {
        case .normal: 1000
        case .away: 1001
        case .protocol: 1002
        case .unsupported: 1003
        case .status: 1005
        case .abnormal: 1006
        case .invalid: 1007
        case .policy: 1008
        case .size: 1009
        case .extension: 1010
        case .error: 1011
        case .restart: 1012
        case .again: 1013
        case .tls: 1015
        case .reserved(let c), .iana(let c), .library(let c), .bad(let c): c
        }
    }

    /// Whether the code may appear in a close frame.
    public var isAllowed: Bool {
        switch self {
        case .bad, .reserved, .status, .abnormal, .tls: false
        default: true
        }
    }

    public var description: String { String(code) }
}
