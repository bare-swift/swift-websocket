// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

/// A random masking key for a client frame.
func generateMask() -> [UInt8] {
    var rng = SystemRandomNumberGenerator()
    let r = rng.next() as UInt32
    return [UInt8(truncatingIfNeeded: r), UInt8(truncatingIfNeeded: r >> 8),
            UInt8(truncatingIfNeeded: r >> 16), UInt8(truncatingIfNeeded: r >> 24)]
}

/// XORs `buffer` with the four-byte `mask`, starting at mask byte 0 (RFC 6455 section 5.3).
/// Applying it twice restores the input.
public func applyMask(_ buffer: inout [UInt8], _ mask: [UInt8]) {
    applyMask(&buffer[...], mask)
}

/// XORs `buffer` with the four-byte `mask`, starting at mask byte 0.
public func applyMask(_ buffer: inout ArraySlice<UInt8>, _ mask: [UInt8]) {
    precondition(mask.count == 4, "a mask has four bytes")
    let m0 = mask[0], m1 = mask[1], m2 = mask[2], m3 = mask[3]
    buffer.withUnsafeMutableBufferPointer { p in
        let n = p.count
        var i = 0
        if n >= 4 {
            let word = UInt32(m0) | UInt32(m1) << 8 | UInt32(m2) << 16 | UInt32(m3) << 24
            let littleEndian = UInt32(littleEndian: word)
            let raw = UnsafeMutableRawBufferPointer(p)
            while i + 4 <= n {
                let v = raw.loadUnaligned(fromByteOffset: i, as: UInt32.self)
                raw.storeBytes(of: v ^ littleEndian, toByteOffset: i, as: UInt32.self)
                i += 4
            }
        }
        while i < n {
            switch i & 3 {
            case 0: p[i] ^= m0
            case 1: p[i] ^= m1
            case 2: p[i] ^= m2
            default: p[i] ^= m3
            }
            i += 1
        }
    }
}

/// The byte-at-a-time masking, kept to check the word-at-a-time version against.
func applyMaskFallback(_ buffer: inout ArraySlice<UInt8>, _ mask: [UInt8]) {
    var k = 0
    for i in buffer.indices {
        buffer[i] ^= mask[k & 3]
        k += 1
    }
}
