import Foundation

/// A run of differing bytes. For positional compare `leftOffset == rightOffset`; the lengths
/// differ only for the final range when the inputs have different sizes.
public struct DiffRange: Equatable, Hashable, Sendable {
    public var leftOffset: Int64
    public var leftLength: Int64
    public var rightOffset: Int64
    public var rightLength: Int64

    public init(leftOffset: Int64, leftLength: Int64, rightOffset: Int64, rightLength: Int64) {
        self.leftOffset = leftOffset
        self.leftLength = leftLength
        self.rightOffset = rightOffset
        self.rightLength = rightLength
    }

    public var leftRange: Range<Int64> { leftOffset..<(leftOffset + leftLength) }
    public var rightRange: Range<Int64> { rightOffset..<(rightOffset + rightLength) }
    /// End offset (exclusive) of the larger side; used for navigation.
    public var end: Int64 { max(leftOffset + leftLength, rightOffset + rightLength) }
}

/// Byte-by-byte comparison at equal offsets (no insertion/deletion alignment).
public enum PositionalCompare {
    /// Compares `a` and `b` at equal offsets.
    ///
    /// Consecutive unequal bytes are coalesced into one range, including across chunk boundaries.
    /// If the lengths differ, the longer input's tail is reported as a final range whose shorter
    /// side has length 0 at the common end offset; if the last differing run ends exactly at
    /// that offset, the tail is merged into it (so left and right lengths differ).
    ///
    /// - Parameter limit: maximum number of ranges returned (values below 1 count as 1). When more
    ///   differences exist, comparison stops early and `truncated` is true.
    /// - Throws: `ByteSourceError.cancelled` when cancelled, or a read error.
    public static func compare(_ a: any ByteReader, _ b: any ByteReader,
                               cancel: CancellationToken? = nil,
                               progress: ((_ done: Int64, _ total: Int64) -> Void)? = nil,
                               limit: Int = 1_000_000) throws -> (ranges: [DiffRange], truncated: Bool) {
        try compare(a, b, cancel: cancel, progress: progress, limit: limit, chunkSize: 1 << 20)
    }

    private struct LimitReached: Error {}

    static func compare(_ a: any ByteReader, _ b: any ByteReader, cancel: CancellationToken?,
                        progress: ((Int64, Int64) -> Void)?, limit: Int, chunkSize: Int) throws -> (ranges: [DiffRange], truncated: Bool) {
        let common = min(a.count, b.count)
        let total = max(a.count, b.count)
        var ranges: [DiffRange] = []
        var runStart: Int64 = -1   // start of the currently open differing run, or -1
        let maxRanges = max(1, limit)

        let size = max(1, chunkSize)
        let other = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
        defer { other.deallocate() }

        func append(_ r: DiffRange) throws {
            if ranges.count >= maxRanges { throw LimitReached() }
            ranges.append(r)
        }
        func close(at end: Int64) throws {
            try append(DiffRange(leftOffset: runStart, leftLength: end - runStart, rightOffset: runStart, rightLength: end - runStart))
            runStart = -1
        }

        do {
            try a.forEachChunk(in: 0..<common, chunkSize: size, cancel: cancel,
                               progress: { done, _ in progress?(done, total) }) { base, left in
                let n = left.count
                let right = UnsafeMutableRawBufferPointer(rebasing: other[0..<n])
                try b.read(base..<(base + Int64(n)), into: right)
                guard let lp = left.baseAddress, let rp = right.baseAddress else { return }
                if runStart < 0 && memcmp(lp, rp, n) == 0 { return }
                var i = 0
                while i < n {
                    if runStart < 0 {
                        // Skip equal bytes quickly.
                        while i < n && left[i] == right[i] { i += 1 }
                        if i < n { runStart = base + Int64(i) }
                    } else {
                        while i < n && left[i] != right[i] { i += 1 }
                        if i < n { try close(at: base + Int64(i)) }
                    }
                }
            }
            try cancel?.check()
            if a.count != b.count {
                let start = runStart >= 0 ? runStart : common
                try append(DiffRange(leftOffset: start, leftLength: a.count - start, rightOffset: start, rightLength: b.count - start))
            } else if runStart >= 0 {
                try close(at: common)
            }
        } catch is LimitReached {
            return (ranges, true)
        }
        progress?(total, total)
        return (ranges, false)
    }
}

public extension RandomAccessCollection where Element == DiffRange, Index == Int {
    /// Index of the first range whose start is greater than `offset` (binary search; ranges must be
    /// sorted by `leftOffset`, as `PositionalCompare` returns them).
    func firstIndex(startingAfter offset: Int64) -> Int? {
        var lo = startIndex, hi = endIndex
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if self[mid].leftOffset > offset { hi = mid } else { lo = mid + 1 }
        }
        return lo < endIndex ? lo : nil
    }

    /// Index of the last range whose start is less than `offset`.
    func lastIndex(startingBefore offset: Int64) -> Int? {
        var lo = startIndex, hi = endIndex
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if self[mid].leftOffset < offset { lo = mid + 1 } else { hi = mid }
        }
        return lo > startIndex ? lo - 1 : nil
    }

    /// Index of the range containing `offset` (on either side), if any.
    func index(containing offset: Int64) -> Int? {
        guard let i = lastIndex(startingBefore: offset + 1) else { return nil }
        return offset < self[i].end ? i : nil
    }

    /// The next difference starting strictly after `offset` ("Find next difference").
    func nextDiff(after offset: Int64) -> DiffRange? { firstIndex(startingAfter: offset).map { self[$0] } }

    /// The previous difference starting strictly before `offset` ("Find previous difference").
    func previousDiff(before offset: Int64) -> DiffRange? { lastIndex(startingBefore: offset).map { self[$0] } }
}
