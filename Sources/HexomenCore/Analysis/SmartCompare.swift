import Foundation

/// What a difference range represents.
public enum DiffKind: String, Sendable {
    /// Bytes present on both sides with different values (or a replaced block of different sizes).
    case changed
    /// Bytes present only on the right side.
    case inserted
    /// Bytes present only on the left side.
    case deleted
}

public extension DiffRange {
    var kind: DiffKind {
        if leftLength == 0 { return .inserted }
        if rightLength == 0 { return .deleted }
        return .changed
    }
}

/// Totals for a comparison, for summaries.
public struct DiffSummary: Equatable, Sendable {
    public var ranges = 0
    public var changedRanges = 0, insertedRanges = 0, deletedRanges = 0
    public var changedBytes: Int64 = 0, insertedBytes: Int64 = 0, deletedBytes: Int64 = 0

    public init(_ diffs: [DiffRange]) {
        ranges = diffs.count
        for d in diffs {
            switch d.kind {
            case .changed: changedRanges += 1; changedBytes += max(d.leftLength, d.rightLength)
            case .inserted: insertedRanges += 1; insertedBytes += d.rightLength
            case .deleted: deletedRanges += 1; deletedBytes += d.leftLength
            }
        }
    }
}

/// Alignment-aware comparison ("smart" compare): like positional compare, but after a mismatch it
/// looks ahead for the point where both files agree again, so an insertion or deletion shows up as one
/// inserted/deleted range instead of making every later byte differ.
///
/// The search is bounded (`lookahead` bytes on each side, matches of `anchor` bytes), so memory use is
/// constant and time stays linear for large files. When no resync is found inside the window, the
/// window is reported as a changed block and comparison continues positionally.
public enum SmartCompare {
    public static let defaultLookahead = 64 * 1024
    public static let defaultAnchor = 16

    public static func compare(_ a: any ByteReader, _ b: any ByteReader,
                               lookahead: Int = defaultLookahead, anchor: Int = defaultAnchor,
                               cancel: CancellationToken? = nil,
                               progress: ((_ done: Int64, _ total: Int64) -> Void)? = nil,
                               limit: Int = 1_000_000) throws -> (ranges: [DiffRange], truncated: Bool) {
        try compare(a, b, lookahead: lookahead, anchor: anchor, cancel: cancel, progress: progress, limit: limit, chunkSize: 1 << 20)
    }

    static func compare(_ a: any ByteReader, _ b: any ByteReader, lookahead: Int, anchor: Int,
                        cancel: CancellationToken?, progress: ((Int64, Int64) -> Void)?,
                        limit: Int, chunkSize: Int) throws -> (ranges: [DiffRange], truncated: Bool) {
        let la = a.count, lb = b.count
        let K = max(4, anchor), L = max(K * 2, lookahead)
        let maxRanges = max(1, limit)
        var out: [DiffRange] = []
        var i: Int64 = 0, j: Int64 = 0
        let total = max(la, lb)

        func emit(_ li: Int64, _ ll: Int64, _ rj: Int64, _ rl: Int64) -> Bool {
            guard ll > 0 || rl > 0 else { return true }
            // Merge with the previous range when they touch on both sides.
            if let last = out.last, last.leftOffset + last.leftLength == li, last.rightOffset + last.rightLength == rj {
                out[out.count - 1] = DiffRange(leftOffset: last.leftOffset, leftLength: last.leftLength + ll,
                                               rightOffset: last.rightOffset, rightLength: last.rightLength + rl)
                return true
            }
            if out.count >= maxRanges { return false }
            out.append(DiffRange(leftOffset: li, leftLength: ll, rightOffset: rj, rightLength: rl))
            return true
        }

        let size = max(64, chunkSize)
        var bufA = [UInt8](repeating: 0, count: size), bufB = [UInt8](repeating: 0, count: size)

        while i < la && j < lb {
            try cancel?.check()
            progress?(max(i, j), total)
            // 1. Skip equal bytes quickly, chunk by chunk.
            let n = Int(min(Int64(size), la - i, lb - j))
            try bufA.withUnsafeMutableBytes { try a.read(i..<(i + Int64(n)), into: $0) }
            try bufB.withUnsafeMutableBytes { try b.read(j..<(j + Int64(n)), into: $0) }
            var k = 0
            if memcmp(bufA, bufB, n) == 0 { k = n } else { while k < n && bufA[k] == bufB[k] { k += 1 } }
            i += Int64(k); j += Int64(k)
            if k == n { continue }

            // 2. Mismatch at (i, j): load look-ahead windows from both sides.
            let wa = try a.bytes(i..<min(la, i + Int64(L + K)))
            let wb = try b.bytes(j..<min(lb, j + Int64(L + K)))

            // 2a. Plain substitution: the next K bytes agree again after d differing bytes at equal offsets.
            var resync: (Int, Int)? = nil
            let subLimit = min(256, wa.count - K, wb.count - K)
            if subLimit > 0 {
                var d = 1
                while d <= subLimit {
                    if wa[d] == wb[d] {
                        var m = 0
                        while m < K && wa[d + m] == wb[d + m] { m += 1 }
                        if m == K { resync = (d, d); break }
                        d += m
                    }
                    d += 1
                }
            }
            // 2b. Insertion/deletion: find the smallest (x + y) where wa[x..<x+K] == wb[y..<y+K].
            if resync == nil, wa.count >= K, wb.count >= K {
                resync = findAnchor(wa, wb, K: K, maxShift: L)
            }

            guard let (x, y) = resync else {
                // 3. No resync inside the window: report it as changed and move on.
                let step = Int64(min(wa.count, wb.count, L))
                if !emit(i, step, j, step) { return (out, true) }
                i += step; j += step
                continue
            }
            if !emit(i, Int64(x), j, Int64(y)) { return (out, true) }
            i += Int64(x); j += Int64(y)
        }
        // Tails: whatever remains on one side only.
        if i < la || j < lb { if !emit(i, la - i, j, lb - j) { return (out, true) } }
        progress?(total, total)
        return (out, false)
    }

    /// Smallest x + y (x, y ≤ maxShift) with K equal bytes at wa[x...] and wb[y...], using an index of
    /// 8-byte keys over `wb`.
    static func findAnchor(_ wa: [UInt8], _ wb: [UInt8], K: Int, maxShift: Int) -> (Int, Int)? {
        func key(_ w: [UInt8], _ p: Int) -> UInt64 {
            var v: UInt64 = 0
            for q in 0..<8 { v = v << 8 | UInt64(w[p + q]) }
            return v
        }
        let lastB = min(maxShift, wb.count - K)
        guard lastB >= 0 else { return nil }
        var index: [UInt64: [Int]] = [:]
        index.reserveCapacity(lastB + 1)
        for y in 0...lastB { index[key(wb, y), default: []].append(y) }
        var best: (Int, Int)? = nil
        let lastA = min(maxShift, wa.count - K)
        guard lastA >= 0 else { return nil }
        for x in 0...lastA {
            if let b = best, x >= b.0 + b.1 { break }
            guard let ys = index[key(wa, x)] else { continue }
            for y in ys {
                if let b = best, x + y >= b.0 + b.1 { break }
                if x == 0 && y == 0 { continue }
                var m = 8
                while m < K && wa[x + m] == wb[y + m] { m += 1 }
                if m == K { best = (x, y); break }
            }
        }
        return best
    }
}

public extension Array where Element == DiffRange {
    /// Maps an offset in the left input to the corresponding offset in the right input, using the
    /// differences (equal regions map 1:1; inside a difference the position is scaled proportionally).
    func mapLeftToRight(_ o: Int64) -> Int64 { map(o, left: true) }
    /// Maps an offset in the right input to the corresponding offset in the left input.
    func mapRightToLeft(_ o: Int64) -> Int64 { map(o, left: false) }

    private func map(_ o: Int64, left: Bool) -> Int64 {
        // Last difference starting at or before o on the source side (ranges are sorted on both sides).
        var lo = 0, hi = count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let start = left ? self[mid].leftOffset : self[mid].rightOffset
            if start <= o { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard found >= 0 else { return o }
        let d = self[found]
        let (s0, sl, t0, tl) = left ? (d.leftOffset, d.leftLength, d.rightOffset, d.rightLength)
                                    : (d.rightOffset, d.rightLength, d.leftOffset, d.leftLength)
        if o >= s0 + sl { return t0 + tl + (o - s0 - sl) }
        if sl == 0 { return t0 }
        return t0 + (tl * (o - s0)) / sl
    }
}
