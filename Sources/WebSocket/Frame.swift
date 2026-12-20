// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

/// The payload of a close frame: a status code and a reason.
public struct CloseFrame: Sendable, Hashable, CustomStringConvertible {
    /// Why the endpoint is closing.
    public var code: CloseCode
    /// A human-readable reason, at most 123 bytes of UTF-8 on the wire.
    public var reason: String

    public init(code: CloseCode, reason: String = "") {
        self.code = code
        self.reason = reason
    }

    public var description: String { "\(reason) (\(code))" }
}

/// The header of a frame (RFC 6455 section 5.2).
public struct FrameHeader: Sendable, Hashable {
    /// The largest header: 2 bytes, an 8-byte length and a 4-byte mask.
    static let maxSize = 14

    /// Whether this is the last frame of a message.
    public var isFinal: Bool
    /// Reserved bit 1, used by extensions such as permessage-deflate.
    public var rsv1: Bool
    /// Reserved bit 2.
    public var rsv2: Bool
    /// Reserved bit 3.
    public var rsv3: Bool
    /// The opcode.
    public var opcode: OpCode
    /// The four-byte masking key, if the frame is masked.
    public var mask: [UInt8]?

    /// A final, unmasked close header, as upstream's `Default`.
    public init(
        isFinal: Bool = true, rsv1: Bool = false, rsv2: Bool = false, rsv3: Bool = false,
        opcode: OpCode = .control(.close), mask: [UInt8]? = nil
    ) {
        self.isFinal = isFinal
        self.rsv1 = rsv1
        self.rsv2 = rsv2
        self.rsv3 = rsv3
        self.opcode = opcode
        self.mask = mask
    }

    /// Parses a header from the start of `input`.
    ///
    /// Returns `nil` while `input` does not hold a whole header; otherwise the header, the
    /// payload length it announces, and the header's own length in bytes.
    public static func parse(
        _ input: ArraySlice<UInt8>
    ) throws(WebSocketError) -> (header: FrameHeader, payloadLength: UInt64, headerLength: Int)? {
        var i = input.startIndex
        guard input.endIndex - i >= 2 else { return nil }
        let first = input[i]
        let second = input[i + 1]
        i += 2

        let opcodeBits = first & 0x0F
        let opcode = OpCode(opcodeBits)
        let masked = second & 0x80 != 0

        var length: UInt64
        let lengthByte = second & 0x7F
        let extra = LengthFormat(byte: lengthByte).extraBytes
        if extra > 0 {
            guard input.endIndex - i >= extra else { return nil }
            length = 0
            for byte in input[i..<i + extra] { length = length << 8 | UInt64(byte) }
            i += extra
        } else {
            length = UInt64(lengthByte)
        }

        var mask: [UInt8]?
        if masked {
            guard input.endIndex - i >= 4 else { return nil }
            mask = Array(input[i..<i + 4])
            i += 4
        }

        switch opcode {
        case .control(.reserved), .data(.reserved): throw .invalidOpcode(opcodeBits)
        default: break
        }

        let header = FrameHeader(
            isFinal: first & 0x80 != 0, rsv1: first & 0x40 != 0, rsv2: first & 0x20 != 0,
            rsv3: first & 0x10 != 0, opcode: opcode, mask: mask)
        return (header, length, i - input.startIndex)
    }

    /// The header's length in bytes for a payload of `length` bytes.
    public func count(payloadLength length: UInt64) -> Int {
        2 + LengthFormat(length: length).extraBytes + (mask == nil ? 0 : 4)
    }

    /// Appends the header for a payload of `length` bytes to `output`.
    public func format(payloadLength length: UInt64, into output: inout [UInt8]) {
        var one = UInt8(opcode)
        if isFinal { one |= 0x80 }
        if rsv1 { one |= 0x40 }
        if rsv2 { one |= 0x20 }
        if rsv3 { one |= 0x10 }
        let format = LengthFormat(length: length)
        output.append(one)
        output.append(format.lengthByte | (mask == nil ? 0 : 0x80))
        switch format {
        case .u8: break
        case .u16:
            output.append(UInt8(truncatingIfNeeded: length >> 8))
            output.append(UInt8(truncatingIfNeeded: length))
        case .u64:
            for shift in stride(from: 56, through: 0, by: -8) {
                output.append(UInt8(truncatingIfNeeded: length >> UInt64(shift)))
            }
        }
        if let mask { output.append(contentsOf: mask) }
    }
}

/// A frame: a header and its payload, unmasked.
public struct Frame: Sendable, Hashable, CustomStringConvertible {
    /// The header.
    public var header: FrameHeader
    /// The payload. A received frame's payload is already unmasked.
    public var payload: [UInt8]

    /// A frame from a header and a payload.
    public init(header: FrameHeader, payload: [UInt8]) {
        self.header = header
        self.payload = payload
    }

    /// The frame's length on the wire, header included.
    public var count: Int { header.count(payloadLength: UInt64(payload.count)) + payload.count }

    /// Whether the frame is empty on the wire. Never true: a header is at least 2 bytes.
    public var isEmpty: Bool { count == 0 }

    var isMasked: Bool { header.mask != nil }

    mutating func setRandomMask() { header.mask = generateMask() }

    /// The payload as text.
    public func text() throws(WebSocketError) -> String {
        try UTF8Check.string(payload[...])
    }

    /// The payload of a close frame.
    func closeFrame() throws(WebSocketError) -> CloseFrame? {
        switch payload.count {
        case 0: return nil
        case 1: throw .invalidCloseSequence
        default:
            let code = CloseCode(UInt16(payload[0]) << 8 | UInt16(payload[1]))
            let reason = try UTF8Check.string(payload[2...])
            return CloseFrame(code: code, reason: reason)
        }
    }

    /// A data frame.
    public static func message(_ data: [UInt8], opcode: OpCode, isFinal: Bool) -> Frame {
        assert({ if case .data = opcode { true } else { false } }(), "Invalid opcode for data frame.")
        return Frame(header: FrameHeader(isFinal: isFinal, opcode: opcode), payload: data)
    }

    /// A pong frame.
    public static func pong(_ data: [UInt8]) -> Frame {
        Frame(header: FrameHeader(opcode: .control(.pong)), payload: data)
    }

    /// A ping frame.
    public static func ping(_ data: [UInt8]) -> Frame {
        Frame(header: FrameHeader(opcode: .control(.ping)), payload: data)
    }

    /// A close frame.
    public static func close(_ frame: CloseFrame?) -> Frame {
        var payload: [UInt8] = []
        if let frame {
            let reason = Array(frame.reason.utf8)
            payload.reserveCapacity(reason.count + 2)
            payload.append(UInt8(truncatingIfNeeded: frame.code.code >> 8))
            payload.append(UInt8(truncatingIfNeeded: frame.code.code))
            payload.append(contentsOf: reason)
        }
        return Frame(header: FrameHeader(), payload: payload)
    }

    /// Appends the frame to `output`, masking the payload if the header has a mask.
    public func format(into output: inout [UInt8]) {
        header.format(payloadLength: UInt64(payload.count), into: &output)
        let start = output.count
        output.append(contentsOf: payload)
        if let mask = header.mask {
            applyMask(&output[start...], mask)
        }
    }

    public var description: String {
        let digits = Array("0123456789abcdef".utf8)
        var hex: [UInt8] = []
        for byte in payload {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0xf)])
        }
        return """

            <FRAME>
            final: \(header.isFinal)
            reserved: \(header.rsv1) \(header.rsv2) \(header.rsv3)
            opcode: \(header.opcode)
            length: \(count)
            payload length: \(payload.count)
            payload: 0x\(String(decoding: hex, as: UTF8.self))

            """
    }
}

/// How a payload length is encoded.
enum LengthFormat {
    case u8(UInt8)
    case u16
    case u64

    init(length: UInt64) {
        if length < 126 {
            self = .u8(UInt8(length))
        } else if length < 65536 {
            self = .u16
        } else {
            self = .u64
        }
    }

    init(byte: UInt8) {
        switch byte & 0x7F {
        case 126: self = .u16
        case 127: self = .u64
        case let b: self = .u8(b)
        }
    }

    var extraBytes: Int {
        switch self {
        case .u8: 0
        case .u16: 2
        case .u64: 8
        }
    }

    var lengthByte: UInt8 {
        switch self {
        case .u8(let b): b
        case .u16: 126
        case .u64: 127
        }
    }
}
