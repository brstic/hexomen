import Foundation

/// Errors raised by checksum computations (besides `ByteSourceError`).
public enum ChecksumError: Error, Equatable, CustomStringConvertible {
    /// The data length is not a multiple of the word size and the rule is `.reject`.
    case partialWord(trailingBytes: Int, wordBytes: Int)

    public var description: String {
        switch self {
        case let .partialWord(t, w):
            return "The data length is not a multiple of the \(w)-byte word size (\(t) trailing byte\(t == 1 ? "" : "s"))."
        }
    }
}

/// How an additive checksum treats a final word that has fewer than `wordBytes` bytes.
///
/// Suppose the word size is 4 and the data ends with the 2 bytes `AA BB`:
///
/// - `.padZeroLow`: the present bytes are the *high-order* bytes of the word and the missing
///   bytes are zero *low-order* bytes. The word value is `0xAABB0000` (big-endian) or
///   `0xBBAA0000` (little-endian).
/// - `.padZeroHigh`: the present bytes are the *low-order* bytes of the word and the missing
///   bytes are zero *high-order* bytes. The word value is `0x0000AABB` (big-endian) or
///   `0x0000BBAA` (little-endian).
/// - `.ignore`: the incomplete word is not added at all.
/// - `.reject`: the computation throws `ChecksumError.partialWord`.
///
/// The default (see `AdditiveChecksumParameters.init`) pads with 0x00 bytes appended at the
/// *end* of the final word in memory order, i.e. as if the data were extended with zero bytes
/// up to the next word boundary. For big-endian words the end of a word holds the low-order bytes
/// (`.padZeroLow`); for little-endian words it holds the high-order bytes (`.padZeroHigh`).
/// Either way the example above yields `0xAABB0000` (BE) or `0x0000BBAA` (LE).
public enum PartialWordRule: Hashable, Sendable {
    case padZeroLow
    case padZeroHigh
    case ignore
    case reject

    /// The rule equivalent to appending zero bytes after the data for the given byte order.
    public static func trailingZeros(bigEndian: Bool) -> PartialWordRule {
        bigEndian ? .padZeroLow : .padZeroHigh
    }
}

/// Parameters of a simple additive checksum: the data is split into words of `wordBytes`
/// bytes (interpreted with the given byte order), the words are summed modulo
/// 2^`accumulatorBits`, and the sum is optionally negated (two's complement), so that
/// adding the result to the sum yields zero.
///
/// If a word is wider than the accumulator, only its low `accumulatorBits` bits contribute.
public struct AdditiveChecksumParameters: Hashable, Sendable {
    /// 1, 2, 4 or 8.
    public let wordBytes: Int
    /// 8, 16, 32 or 64.
    public let accumulatorBits: Int
    public let bigEndian: Bool
    /// Return the two's complement of the sum instead of the sum.
    public let negate: Bool
    public let partialWord: PartialWordRule

    /// - Parameter partialWord: `nil` selects `PartialWordRule.trailingZeros(bigEndian:)`.
    public init(wordBytes: Int = 1, accumulatorBits: Int = 8, bigEndian: Bool = false,
                negate: Bool = false, partialWord: PartialWordRule? = nil) {
        precondition([1, 2, 4, 8].contains(wordBytes), "wordBytes must be 1, 2, 4 or 8")
        precondition([8, 16, 32, 64].contains(accumulatorBits), "accumulatorBits must be 8, 16, 32 or 64")
        self.wordBytes = wordBytes
        self.accumulatorBits = accumulatorBits
        self.bigEndian = bigEndian
        self.negate = negate
        self.partialWord = partialWord ?? .trailingZeros(bigEndian: bigEndian)
    }

    var mask: UInt64 { accumulatorBits == 64 ? ~0 : (UInt64(1) << UInt64(accumulatorBits)) - 1 }
}

/// Streaming additive checksum.
public struct AdditiveChecksum {
    public let parameters: AdditiveChecksumParameters
    private var sum: UInt64 = 0
    private var pending: [UInt8] = []

    public init(_ p: AdditiveChecksumParameters) {
        parameters = p
        pending.reserveCapacity(p.wordBytes)
    }

    @inline(__always)
    private func wordValue(_ bytes: UnsafeRawBufferPointer, _ start: Int, _ n: Int) -> UInt64 {
        var v: UInt64 = 0
        if parameters.bigEndian {
            for i in 0..<n { v = (v << 8) | UInt64(bytes[start + i]) }
        } else {
            for i in stride(from: n - 1, through: 0, by: -1) { v = (v << 8) | UInt64(bytes[start + i]) }
        }
        return v
    }

    public mutating func update(_ buf: UnsafeRawBufferPointer) {
        let w = parameters.wordBytes
        var i = 0
        let n = buf.count
        if w == 1 {
            var s = sum
            for b in buf { s &+= UInt64(b) }
            sum = s
            return
        }
        // Complete a word left over from the previous call.
        while !pending.isEmpty && i < n {
            pending.append(buf[i]); i += 1
            if pending.count == w {
                let v = pending.withUnsafeBytes { wordValue($0, 0, w) }
                sum &+= v
                pending.removeAll(keepingCapacity: true)
            }
        }
        var s = sum
        while i + w <= n {
            s &+= wordValue(buf, i, w)
            i += w
        }
        sum = s
        while i < n { pending.append(buf[i]); i += 1 }
    }

    public mutating func update(_ bytes: [UInt8]) { bytes.withUnsafeBytes { update($0) } }

    /// Returns the checksum, masked to `accumulatorBits`. Throws `ChecksumError.partialWord`
    /// only when the rule is `.reject` and an incomplete word remains.
    public func finalize() throws -> UInt64 {
        var s = sum
        if !pending.isEmpty {
            let w = parameters.wordBytes
            let k = pending.count
            switch parameters.partialWord {
            case .ignore: break
            case .reject: throw ChecksumError.partialWord(trailingBytes: k, wordBytes: w)
            case .padZeroHigh, .padZeroLow:
                let v = pending.withUnsafeBytes { wordValue($0, 0, k) }
                s &+= parameters.partialWord == .padZeroLow ? v << UInt64(8 * (w - k)) : v
            }
        }
        if parameters.negate { s = 0 &- s }
        return s & parameters.mask
    }
}
