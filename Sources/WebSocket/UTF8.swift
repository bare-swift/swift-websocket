// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

/// The result of validating UTF-8, like Rust's `str::from_utf8` error. The crate's `utf8`
/// module.
enum UTF8Check: Equatable {
    /// All of the input is valid.
    case valid
    /// The input is valid up to `validUpTo`, then ends partway through a sequence that
    /// could still be valid.
    case incomplete(validUpTo: Int)
    /// The input is valid up to `validUpTo`, then has an invalid sequence of `errorLength`
    /// bytes.
    case invalid(validUpTo: Int, errorLength: Int)

    /// Validates `bytes` (RFC 3629: no overlongs, surrogates or code points over U+10FFFF).
    static func check(_ bytes: ArraySlice<UInt8>) -> UTF8Check {
        bytes.withUnsafeBufferPointer { p in
            let n = p.count
            var i = 0
            while i < n {
                let b = p[i]
                if b < 0x80 {
                    i += 1
                    continue
                }
                let width: Int
                let low: UInt8
                let high: UInt8
                switch b {
                case 0xC2...0xDF: width = 2; low = 0x80; high = 0xBF
                case 0xE0: width = 3; low = 0xA0; high = 0xBF
                case 0xE1...0xEC, 0xEE...0xEF: width = 3; low = 0x80; high = 0xBF
                case 0xED: width = 3; low = 0x80; high = 0x9F
                case 0xF0: width = 4; low = 0x90; high = 0xBF
                case 0xF1...0xF3: width = 4; low = 0x80; high = 0xBF
                case 0xF4: width = 4; low = 0x80; high = 0x8F
                default: return .invalid(validUpTo: i, errorLength: 1)
                }
                guard i + 1 < n else { return .incomplete(validUpTo: i) }
                guard (low...high).contains(p[i + 1]) else { return .invalid(validUpTo: i, errorLength: 1) }
                var k = 2
                while k < width {
                    guard i + k < n else { return .incomplete(validUpTo: i) }
                    guard (0x80...0xBF).contains(p[i + k]) else { return .invalid(validUpTo: i, errorLength: k) }
                    k += 1
                }
                i += width
            }
            return .valid
        }
    }

    /// `bytes` as a string, or a `utf8` error describing the first invalid sequence.
    static func string(_ bytes: ArraySlice<UInt8>) throws(WebSocketError) -> String {
        switch check(bytes) {
        case .valid:
            return String(decoding: bytes, as: UTF8.self)
        case .incomplete(let valid):
            throw .utf8("incomplete utf-8 byte sequence from index \(valid)")
        case .invalid(let valid, let length):
            throw .utf8("invalid utf-8 sequence of \(length) bytes from index \(valid)")
        }
    }
}

/// Collects a text message across fragments, validating as it goes so that invalid
/// UTF-8 fails at the fragment that contains it. The crate's `StringCollector`.
struct StringCollector: Sendable {
    private var data: [UInt8] = []
    /// The last bytes of the previous fragment: a sequence that is not complete yet.
    private var incomplete: [UInt8] = []

    var count: Int { data.count + incomplete.count }

    mutating func extend(_ tail: ArraySlice<UInt8>) throws(WebSocketError) {
        let input: ArraySlice<UInt8> = incomplete.isEmpty ? tail : (incomplete + tail)[...]
        let base = data.count
        switch UTF8Check.check(input) {
        case .valid:
            data.append(contentsOf: input)
            incomplete = []
        case .incomplete(let valid):
            data.append(contentsOf: input.prefix(valid))
            incomplete = Array(input.dropFirst(valid))
        case .invalid(let valid, let length):
            data.append(contentsOf: input.prefix(valid))
            let bad = input.dropFirst(valid).prefix(length)
            throw .utf8("invalid utf-8 sequence \(bad.map { $0 }) after \(base + valid) valid bytes")
        }
    }

    func string() throws(WebSocketError) -> String {
        guard incomplete.isEmpty else { throw .utf8("incomplete string: \(incomplete)") }
        return String(decoding: data, as: UTF8.self)
    }
}
