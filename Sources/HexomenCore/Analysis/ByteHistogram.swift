import Foundation

/// Byte-value frequency distribution of a range.
public struct ByteHistogram: Equatable, Sendable {
    /// 256 counters, indexed by byte value.
    public let counts: [UInt64]
    /// Sum of `counts` (equals the number of bytes analysed).
    public let total: UInt64

    public init(counts: [UInt64]) {
        precondition(counts.count == 256, "A histogram needs exactly 256 counters")
        self.counts = counts
        self.total = counts.reduce(0, &+)
    }

    /// Share of byte value `b` in percent (0...100). 0 for an empty histogram.
    public func percentage(_ b: UInt8) -> Double {
        total == 0 ? 0 : Double(counts[Int(b)]) * 100 / Double(total)
    }

    /// The `n` most frequent byte values with a non-zero count, by descending count
    /// (ties broken by ascending byte value).
    public func top(_ n: Int) -> [(byte: UInt8, count: UInt64)] {
        guard n > 0 else { return [] }
        return (0..<256)
            .filter { counts[$0] > 0 }
            .sorted { counts[$0] != counts[$1] ? counts[$0] > counts[$1] : $0 < $1 }
            .prefix(n)
            .map { (byte: UInt8($0), count: counts[$0]) }
    }

    /// Shannon entropy in bits per byte (0...8). 0 for an empty histogram.
    public var entropyBitsPerByte: Double {
        guard total > 0 else { return 0 }
        let t = Double(total)
        var h = 0.0
        for c in counts where c > 0 {
            let p = Double(c) / t
            h -= p * log2(p)
        }
        return max(0, h)
    }

    /// Number of distinct byte values present.
    public var distinctValues: Int { counts.lazy.filter { $0 > 0 }.count }

    public static func compute(reader: any ByteReader, range: Range<Int64>,
                               cancel: CancellationToken? = nil,
                               progress: ((_ done: Int64, _ total: Int64) -> Void)? = nil) throws -> ByteHistogram {
        try compute(reader: reader, range: range, cancel: cancel, progress: progress, chunkSize: 1 << 20)
    }

    static func compute(reader: any ByteReader, range: Range<Int64>, cancel: CancellationToken?,
                        progress: ((Int64, Int64) -> Void)?, chunkSize: Int) throws -> ByteHistogram {
        var counts = [UInt64](repeating: 0, count: 256)
        try counts.withUnsafeMutableBufferPointer { c in
            try reader.forEachChunk(in: range, chunkSize: chunkSize, cancel: cancel, progress: progress) { _, buf in
                for b in buf { c[Int(b)] &+= 1 }
            }
        }
        try cancel?.check()
        return ByteHistogram(counts: counts)
    }
}
