import Foundation

/// MD2 message digest (RFC 1319, including the published erratum for the checksum step).
/// Provided only for compatibility; MD2 is cryptographically broken.
public struct MD2Hasher {
    static let s: [UInt8] = [
        41, 46, 67, 201, 162, 216, 124, 1, 61, 54, 84, 161, 236, 240, 6, 19,
        98, 167, 5, 243, 192, 199, 115, 140, 152, 147, 43, 217, 188, 76, 130, 202,
        30, 155, 87, 60, 253, 212, 224, 22, 103, 66, 111, 24, 138, 23, 229, 18,
        190, 78, 196, 214, 218, 158, 222, 73, 160, 251, 245, 142, 187, 47, 238, 122,
        169, 104, 121, 145, 21, 178, 7, 63, 148, 194, 16, 137, 11, 34, 95, 33,
        128, 127, 93, 154, 90, 144, 50, 39, 53, 62, 204, 231, 191, 247, 151, 3,
        255, 25, 48, 179, 72, 165, 181, 209, 215, 94, 146, 42, 172, 86, 170, 198,
        79, 184, 56, 210, 150, 164, 125, 182, 118, 252, 107, 226, 156, 116, 4, 241,
        69, 157, 112, 89, 100, 113, 135, 32, 134, 91, 207, 101, 230, 45, 168, 2,
        27, 96, 37, 173, 174, 176, 185, 246, 28, 70, 97, 105, 52, 64, 126, 15,
        85, 71, 163, 35, 221, 81, 175, 58, 195, 92, 249, 206, 186, 197, 234, 38,
        44, 83, 13, 110, 133, 40, 132, 9, 211, 223, 205, 244, 65, 129, 77, 82,
        106, 220, 55, 200, 108, 193, 171, 250, 36, 225, 123, 8, 12, 189, 177, 74,
        120, 136, 149, 139, 227, 99, 232, 109, 233, 203, 213, 254, 59, 0, 29, 57,
        242, 239, 183, 14, 102, 88, 208, 228, 166, 119, 114, 248, 235, 117, 75, 10,
        49, 68, 80, 180, 143, 237, 31, 26, 219, 153, 141, 51, 159, 17, 131, 20,
    ]

    private var state = [UInt8](repeating: 0, count: 48)
    private var checksum = [UInt8](repeating: 0, count: 16)
    private var buffer = [UInt8](repeating: 0, count: 16)
    private var bufferCount = 0

    public init() {}

    private mutating func processBlock(_ block: UnsafeRawBufferPointer) {
        let s = MD2Hasher.s
        // Checksum update (RFC 1319 erratum: C[j] ^= S[M[j] ^ L]).
        var l = checksum[15]
        for j in 0..<16 {
            checksum[j] ^= s[Int(block[j] ^ l)]
            l = checksum[j]
        }
        for j in 0..<16 {
            state[16 + j] = block[j]
            state[32 + j] = state[16 + j] ^ state[j]
        }
        var t: UInt8 = 0
        for j in 0..<18 {
            for k in 0..<48 {
                state[k] ^= s[Int(t)]
                t = state[k]
            }
            t = t &+ UInt8(j)
        }
    }

    public mutating func update(_ buf: UnsafeRawBufferPointer) {
        var i = 0
        let n = buf.count
        if bufferCount > 0 {
            while bufferCount < 16 && i < n { buffer[bufferCount] = buf[i]; bufferCount += 1; i += 1 }
            if bufferCount == 16 {
                let b = buffer
                b.withUnsafeBytes { processBlock($0) }
                bufferCount = 0
            }
        }
        while i + 16 <= n {
            processBlock(UnsafeRawBufferPointer(rebasing: buf[i..<(i + 16)]))
            i += 16
        }
        while i < n { buffer[bufferCount] = buf[i]; bufferCount += 1; i += 1 }
    }

    public mutating func update(_ bytes: [UInt8]) { bytes.withUnsafeBytes { update($0) } }

    /// Returns the 16-byte digest. Does not change the state.
    public func finalize() -> [UInt8] {
        var copy = self
        let pad = 16 - bufferCount
        copy.update([UInt8](repeating: UInt8(pad), count: pad))
        let c = copy.checksum
        copy.update(c)
        return Array(copy.state[0..<16])
    }
}

/// MD4 message digest (RFC 1320). Provided only for compatibility; MD4 is cryptographically broken.
public struct MD4Hasher {
    private var h: (UInt32, UInt32, UInt32, UInt32) = (0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476)
    private var buffer = [UInt8](repeating: 0, count: 64)
    private var bufferCount = 0
    private var length: UInt64 = 0

    public init() {}

    @inline(__always) private static func rotl(_ x: UInt32, _ s: UInt32) -> UInt32 { (x << s) | (x >> (32 - s)) }

    private mutating func processBlock(_ block: UnsafeRawBufferPointer) {
        var x = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 {
            let o = i * 4
            x[i] = UInt32(block[o]) | UInt32(block[o + 1]) << 8 | UInt32(block[o + 2]) << 16 | UInt32(block[o + 3]) << 24
        }
        var (a, b, c, d) = h
        func f(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (~x & z) }
        func g(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (x & z) | (y & z) }
        func hh(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { x ^ y ^ z }

        // Round 1
        let r1: [UInt32] = [3, 7, 11, 19]
        for i in 0..<16 {
            let t = MD4Hasher.rotl(a &+ f(b, c, d) &+ x[i], r1[i % 4])
            (a, b, c, d) = (d, t, b, c)
        }
        // Round 2
        let r2: [UInt32] = [3, 5, 9, 13]
        let o2 = [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15]
        for i in 0..<16 {
            let t = MD4Hasher.rotl(a &+ g(b, c, d) &+ x[o2[i]] &+ 0x5A827999, r2[i % 4])
            (a, b, c, d) = (d, t, b, c)
        }
        // Round 3
        let r3: [UInt32] = [3, 9, 11, 15]
        let o3 = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]
        for i in 0..<16 {
            let t = MD4Hasher.rotl(a &+ hh(b, c, d) &+ x[o3[i]] &+ 0x6ED9EBA1, r3[i % 4])
            (a, b, c, d) = (d, t, b, c)
        }
        h = (h.0 &+ a, h.1 &+ b, h.2 &+ c, h.3 &+ d)
    }

    public mutating func update(_ buf: UnsafeRawBufferPointer) {
        length &+= UInt64(buf.count)
        var i = 0
        let n = buf.count
        if bufferCount > 0 {
            while bufferCount < 64 && i < n { buffer[bufferCount] = buf[i]; bufferCount += 1; i += 1 }
            if bufferCount == 64 {
                let b = buffer
                b.withUnsafeBytes { processBlock($0) }
                bufferCount = 0
            }
        }
        while i + 64 <= n {
            processBlock(UnsafeRawBufferPointer(rebasing: buf[i..<(i + 64)]))
            i += 64
        }
        while i < n { buffer[bufferCount] = buf[i]; bufferCount += 1; i += 1 }
    }

    public mutating func update(_ bytes: [UInt8]) { bytes.withUnsafeBytes { update($0) } }

    /// Returns the 16-byte digest. Does not change the state.
    public func finalize() -> [UInt8] {
        var copy = self
        let bitLength = length &* 8
        var pad: [UInt8] = [0x80]
        let padZeros = (bufferCount < 56 ? 55 - bufferCount : 119 - bufferCount)
        pad += [UInt8](repeating: 0, count: padZeros)
        for i in 0..<8 { pad.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(8 * i))) }
        copy.update(pad)
        var out: [UInt8] = []
        out.reserveCapacity(16)
        for word in [copy.h.0, copy.h.1, copy.h.2, copy.h.3] {
            for i in 0..<4 { out.append(UInt8(truncatingIfNeeded: word >> UInt32(8 * i))) }
        }
        return out
    }
}
