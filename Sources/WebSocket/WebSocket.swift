// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

/// Which end of the connection this is. Clients mask their frames; servers do not.
public enum Role: Sendable, Hashable {
    case server
    case client
}

/// Protocol limits. The crate's `WebSocketConfig`, without its I/O buffer sizes.
public struct WebSocketConfig: Sendable, Hashable {
    /// The largest message accepted, in bytes; `nil` for no limit. The default is 64 MiB.
    public var maxMessageSize: Int?
    /// The largest frame payload accepted, in bytes; `nil` for no limit. The default is
    /// 16 MiB.
    public var maxFrameSize: Int?
    /// Whether a server accepts unmasked frames from clients, which RFC 6455 forbids.
    /// The default is `false`.
    public var acceptUnmaskedFrames: Bool

    public init(maxMessageSize: Int? = 64 << 20, maxFrameSize: Int? = 16 << 20, acceptUnmaskedFrames: Bool = false) {
        self.maxMessageSize = maxMessageSize
        self.maxFrameSize = maxFrameSize
        self.acceptUnmaskedFrames = acceptUnmaskedFrames
    }
}

/// A WebSocket connection's protocol state, without I/O. The crate's `WebSocketContext`.
///
/// Feed it the bytes you read, take the messages it returns, and write out the bytes it
/// produces:
///
/// ```swift
/// var ws = WebSocket(role: .server)
/// ws.feed(bytesFromSocket)
/// while let message = try ws.read() {
///     if case .text(let s) = message { try ws.send(.text(s)) }   // echo
/// }
/// var output: [UInt8] = []
/// ws.write(into: &output)      // includes pongs and close replies
/// // write `output` to the socket
/// ```
///
/// Pings are answered and a peer's close is acknowledged by queueing frames; they go out
/// with the next ``write(into:maxBytes:)``. When ``read()`` or ``send(_:)`` throws
/// ``WebSocketError/connectionClosed``, write out what is pending and close the socket.
public struct WebSocket: Sendable {
    /// The connection state.
    public enum State: Sendable, Hashable {
        /// Messages flow both ways.
        case active
        /// We sent a close frame and wait for the reply.
        case closedByUs
        /// The peer sent a close frame; ours is queued.
        case closedByPeer
        /// Both close frames have been exchanged.
        case closeAcknowledged
        /// The connection is over.
        case terminated

        var isActive: Bool { self == .active }
        var canRead: Bool { self == .active || self == .closedByUs }
    }

    /// Which end this is.
    public let role: Role
    /// The limits in force.
    public var config: WebSocketConfig
    /// The current state.
    public private(set) var state: State = .active

    private var codec: FrameCodec
    private var incomplete: IncompleteMessage?
    /// permessage-deflate, if negotiated.
    private var deflate: DeflateState?
    /// A compressed message whose frames have not all arrived: its type and payload so far.
    private var compressed: (type: MessageType, payload: [UInt8])?
    private var additionalSend: Frame?
    private var output: [UInt8] = []
    private var outputStart = 0

    /// A connection whose handshake is done.
    ///
    /// Pass `deflate`, from ``ServerHandshake/response(for:compression:)`` or
    /// ``PerMessageDeflate/negotiateClient(_:config:)``, if the handshake agreed on
    /// permessage-deflate: text and binary messages are then sent compressed, and
    /// compressed messages (RSV1) are accepted.
    public init(role: Role, config: WebSocketConfig = WebSocketConfig(), deflate: NegotiatedDeflate? = nil) {
        self.role = role
        self.config = config
        codec = FrameCodec()
        self.deflate = deflate.map { DeflateState($0, role: role, maxMessageSize: config.maxMessageSize) }
    }

    /// A connection that starts with bytes already read past the handshake.
    public init(
        partiallyRead part: some Sequence<UInt8>, role: Role, config: WebSocketConfig = WebSocketConfig(),
        deflate: NegotiatedDeflate? = nil
    ) {
        self.role = role
        self.config = config
        codec = FrameCodec(partiallyRead: part)
        self.deflate = deflate.map { DeflateState($0, role: role, maxMessageSize: config.maxMessageSize) }
    }

    /// The permessage-deflate parameters in force, if any.
    public var negotiatedDeflate: NegotiatedDeflate? { deflate?.parameters }

    /// Whether messages can still be read.
    public var canRead: Bool { state.canRead }
    /// Whether messages can still be sent.
    public var canWrite: Bool { state.isActive }
    /// Whether there are bytes waiting for ``write(into:maxBytes:)``.
    public var hasPendingOutput: Bool { additionalSend != nil || outputStart < output.count }

    /// Adds bytes read from the peer.
    public mutating func feed(_ bytes: some Sequence<UInt8>) {
        codec.feed(bytes)
    }

    /// The next message, or `nil` until enough bytes have been fed.
    ///
    /// Throws ``WebSocketError/connectionClosed`` once the close handshake is complete on
    /// a server; write out the pending output, then close the socket.
    public mutating func read() throws(WebSocketError) -> Message? {
        // Do not read from already closed connections.
        guard state != .terminated else { throw .alreadyClosed }
        while true {
            if additionalSend != nil {
                // Pings and closes are answered even while reading.
                try writeQueued(nil)
            } else if role == .server && !state.canRead {
                state = .terminated
                throw .connectionClosed
            }
            guard let result = try readMessageFrame() else { return nil }
            if let message = result { return message }
        }
    }

    /// Tells the connection that the peer closed the stream. Throws
    /// ``WebSocketError/connectionClosed`` after a close handshake, or
    /// ``WebSocketError/resetWithoutClosingHandshake`` without one.
    public mutating func receivedEOF() throws(WebSocketError) {
        let previous = state
        state = .terminated
        switch previous {
        case .closedByPeer, .closeAcknowledged: throw .connectionClosed
        case .terminated: throw .alreadyClosed
        default: throw .resetWithoutClosingHandshake
        }
    }

    /// Queues a message. Sending ``Message/close(_:)`` starts the close handshake.
    public mutating func send(_ message: Message) throws(WebSocketError) {
        // When terminated, return AlreadyClosed.
        guard state != .terminated else { throw .alreadyClosed }
        // Do not write after sending a close frame.
        guard state.isActive else { throw .sendAfterClosing }
        let frame: Frame
        switch message {
        case .text(let s): frame = compressing(Array(s.utf8), .text)
        case .binary(let d): frame = compressing(d, .binary)
        case .ping(let d): frame = .ping(d)
        case .pong(let d):
            setAdditional(.pong(d))
            try writeQueued(nil)
            return
        case .close(let c):
            try close(c)
            return
        case .frame(let f): frame = f
        }
        try writeQueued(frame)
    }

    /// Starts the close handshake, if it has not started, and queues pending replies.
    public mutating func close(_ frame: CloseFrame? = nil) throws(WebSocketError) {
        if state == .active {
            state = .closedByUs
            try writeQueued(.close(frame))
        }
        try writeQueued(nil)
    }

    /// Moves pending bytes to `output`, at most `maxBytes`. Returns how many were added.
    /// Call it again until it returns 0 or ``hasPendingOutput`` is false.
    @discardableResult
    public mutating func write(into output: inout [UInt8], maxBytes: Int = .max) -> Int {
        if let frame = additionalSend {
            additionalSend = nil
            buffer(frame)
        }
        let n = min(maxBytes, self.output.count - outputStart)
        guard n > 0 else { return 0 }
        output.append(contentsOf: self.output[outputStart..<outputStart + n])
        outputStart += n
        if outputStart == self.output.count {
            self.output.removeAll(keepingCapacity: true)
            outputStart = 0
        }
        return n
    }

    // MARK: Internals

    /// A data frame for `payload`, compressed with RSV1 set if permessage-deflate is on. An
    /// empty payload is sent as it is, as the crate does.
    private mutating func compressing(_ payload: [UInt8], _ type: DataOpCode) -> Frame {
        guard deflate != nil, !payload.isEmpty else { return .message(payload, opcode: .data(type), isFinal: true) }
        var frame = Frame.message(deflate!.compress(payload), opcode: .data(type), isFinal: true)
        frame.header.rsv1 = true
        return frame
    }

    /// The message from a whole compressed payload.
    private mutating func inflate(_ payload: [UInt8], _ type: MessageType) throws(WebSocketError) -> Message {
        let data = try deflate!.decompress(payload, maxSize: config.maxMessageSize)
        switch type {
        case .text: return .text(try UTF8Check.string(data[...]))
        case .binary: return .binary(data)
        }
    }

    /// The crate's `_write`: buffers `frame` and any queued pong or close, then ends the
    /// connection if a server has finished the close handshake.
    private mutating func writeQueued(_ frame: Frame?) throws(WebSocketError) {
        if let frame { buffer(frame) }
        // Upon receipt of a Ping frame, an endpoint MUST send a Pong frame in response,
        // unless it already received a Close frame. (RFC 6455)
        if let queued = additionalSend {
            additionalSend = nil
            buffer(queued)
        }
        // The server SHOULD close the TCP connection first, so it holds TIME_WAIT. (RFC 6455)
        if role == .server && !state.canRead {
            state = .terminated
            throw .connectionClosed
        }
    }

    private mutating func buffer(_ frame: Frame) {
        var frame = frame
        // If the data is being sent by the client, the frame(s) MUST be masked. (RFC 6455)
        if role == .client { frame.setRandomMask() }
        frame.format(into: &output)
    }

    private mutating func setAdditional(_ frame: Frame) {
        // A queued close is never replaced; a queued pong is replaced by a newer frame.
        if additionalSend == nil || additionalSend?.header.opcode == .control(.pong) {
            additionalSend = frame
        }
    }

    /// `nil` when more input is needed; `.some(nil)` when a frame was consumed without
    /// completing a message.
    private mutating func readMessageFrame() throws(WebSocketError) -> Message?? {
        guard let frame = try codec.readFrame(
            maxSize: config.maxFrameSize, unmask: role == .server,
            acceptUnmasked: config.acceptUnmaskedFrames)
        else { return nil }

        guard state.canRead else { throw .receivedAfterClosing }
        // MUST be 0 unless an extension is negotiated that defines meanings for non-zero values.
        let h = frame.header
        if h.rsv2 || h.rsv3 { throw .nonZeroReservedBits }
        if h.rsv1 {
            // permessage-deflate sets RSV1 on the first frame of a compressed message, and
            // never on a control or continuation frame (RFC 7692 § 6.1).
            guard deflate != nil, case .data(let data) = h.opcode, data != .continue else {
                throw .nonZeroReservedBits
            }
        }
        // A client MUST close a connection if it detects a masked frame. (RFC 6455)
        if role == .client && frame.isMasked { throw .maskedFrameFromServer }

        switch h.opcode {
        case .control(let control):
            // All control frames MUST have a payload length of 125 bytes or less and MUST
            // NOT be fragmented. (RFC 6455)
            guard h.isFinal else { throw .fragmentedControlFrame }
            guard frame.payload.count <= 125 else { throw .controlFrameTooBig }
            switch control {
            case .close:
                return .some(doClose(try frame.closeFrame()).map { Message.close($0) })
            case .reserved(let i):
                throw .unknownControlFrameType(i)
            case .ping:
                // No ping processing after we sent a close frame.
                if state.isActive { setAdditional(.pong(frame.payload)) }
                return .some(.ping(frame.payload))
            case .pong:
                return .some(.pong(frame.payload))
            }

        case .data(let data):
            let fin = h.isFinal
            // A compressed message is gathered whole, then decompressed (the crate's
            // `DeflateDecoder::decode` runs on the final frame).
            if data == .continue, let (type, payload) = compressed {
                try checkMaxSize(payload.count + frame.payload.count, config.maxMessageSize)
                compressed = nil
                let gathered = payload + frame.payload
                guard fin else {
                    compressed = (type, gathered)
                    return .some(nil)
                }
                return .some(try inflate(gathered, type))
            }
            if h.rsv1 {
                guard incomplete == nil && compressed == nil else { throw .expectedFragment(data) }
                let type: MessageType
                switch data {
                case .text: type = .text
                case .binary: type = .binary
                case .continue: throw .unexpectedContinueFrame  // unreachable: checked above
                case .reserved(let i): throw .unknownDataFrameType(i)
                }
                try checkMaxSize(frame.payload.count, config.maxMessageSize)
                guard fin else {
                    compressed = (type, frame.payload)
                    return .some(nil)
                }
                return .some(try inflate(frame.payload, type))
            }
            if compressed != nil { throw .expectedFragment(data) }
            var started: (payload: [UInt8], type: MessageType)?
            switch (data, incomplete != nil) {
            case (.continue, false): throw .unexpectedContinueFrame
            case (.continue, true):
                try incomplete!.extend(frame.payload[...], sizeLimit: config.maxMessageSize)
            case (_, true): throw .expectedFragment(data)
            case (.text, false): started = (frame.payload, .text)
            case (.binary, false): started = (frame.payload, .binary)
            case (.reserved(let i), false): throw .unknownDataFrameType(i)
            }

            switch (started, fin) {
            case (nil, true):
                let message = try incomplete!.complete()
                incomplete = nil
                return .some(message)
            case (nil, false):
                return .some(nil)
            case (let (payload, type)?, true):
                try checkMaxSize(payload.count, config.maxMessageSize)
                switch type {
                case .text: return .some(.text(try UTF8Check.string(payload[...])))
                case .binary: return .some(.binary(payload))
                }
            case (let (payload, type)?, false):
                var message = IncompleteMessage(type)
                try message.extend(payload[...], sizeLimit: config.maxMessageSize)
                incomplete = message
                return .some(nil)
            }
        }
    }

    /// The crate's `do_close`: `nil` to ignore the frame, otherwise the close to report.
    private mutating func doClose(_ close: CloseFrame?) -> CloseFrame?? {
        switch state {
        case .active:
            state = .closedByPeer
            let reply = close.map { frame in
                frame.code.isAllowed ? frame : CloseFrame(code: .protocol, reason: "Protocol violation")
            }
            setAdditional(.close(reply))
            return .some(reply)
        case .closedByPeer, .closeAcknowledged:
            // Already closed; ignore.
            return nil
        case .closedByUs:
            // The peer's reply.
            state = .closeAcknowledged
            return .some(close)
        case .terminated:
            preconditionFailure("unreachable: reading after termination")
        }
    }
}

private func checkMaxSize(_ size: Int, _ maxSize: Int?) throws(WebSocketError) {
    if let maxSize, size > maxSize {
        throw .messageTooLong(size: size, maxSize: maxSize)
    }
}
