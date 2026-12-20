// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

/// Reads frames from bytes you supply, without touching a socket. The crate's
/// `FrameSocket` and `FrameCodec`, sans-IO.
///
/// ```swift
/// var codec = FrameCodec()
/// codec.feed(bytesFromSocket)
/// while let frame = try codec.read(maxSize: nil) { ... }
/// ```
public struct FrameCodec: Sendable {
    private var buffer: [UInt8] = []
    private var start = 0
    private var header: (FrameHeader, UInt64)?

    /// A codec with no input.
    public init() {}

    /// A codec that starts with bytes already read, such as those after a handshake head.
    public init(partiallyRead part: some Sequence<UInt8>) {
        buffer = Array(part)
    }

    /// Adds bytes read from the peer.
    public mutating func feed(_ bytes: some Sequence<UInt8>) {
        if start > 0 && start == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            start = 0
        }
        buffer.append(contentsOf: bytes)
    }

    /// The bytes fed but not yet part of a returned frame, including a parsed header's
    /// payload so far.
    public var remaining: ArraySlice<UInt8> { buffer[start...] }

    /// The next frame, or `nil` until enough bytes have been fed. The frame is returned
    /// as it was received: a masked frame keeps its mask in the header.
    ///
    /// - Parameter maxSize: the largest payload accepted; `nil` for no limit.
    public mutating func read(maxSize: Int?) throws(WebSocketError) -> Frame? {
        try readFrame(maxSize: maxSize, unmask: false, acceptUnmasked: true)
    }

    /// Appends `frame` to `output`.
    public func write(_ frame: Frame, into output: inout [UInt8]) {
        frame.format(into: &output)
    }

    mutating func readFrame(maxSize: Int?, unmask: Bool, acceptUnmasked: Bool) throws(WebSocketError) -> Frame? {
        let maxSize = maxSize ?? Int.max
        if header == nil {
            guard let (parsed, length, used) = try FrameHeader.parse(buffer[start...]) else { return nil }
            // Enforce the frame size limit before waiting for the payload.
            if length > UInt64(maxSize) {
                throw .messageTooLong(size: length > UInt64(Int.max) ? Int.max : Int(length), maxSize: maxSize)
            }
            start += used
            header = (parsed, length)
        }
        guard let (current, length) = header else { return nil }
        let len = Int(length)
        guard buffer.count - start >= len else { return nil }

        var h = current
        var payload = Array(buffer[start..<start + len])
        start += len
        header = nil
        compact()

        if unmask {
            if let mask = h.mask {
                // A server MUST remove masking for data frames received from a client. (RFC 6455)
                applyMask(&payload, mask)
                h.mask = nil
            } else if !acceptUnmasked {
                // The server MUST close the connection upon receiving a frame that is not masked.
                throw .unmaskedFrameFromClient
            }
        }
        return Frame(header: h, payload: payload)
    }

    /// Drops consumed bytes once they make up most of the buffer.
    private mutating func compact() {
        if start == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            start = 0
        } else if start > 4096 && start > buffer.count / 2 {
            buffer.removeFirst(start)
            start = 0
        }
    }
}
