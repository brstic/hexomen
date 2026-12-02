import Foundation

/// One displayed row.
public struct RowInfo: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case data
        /// A folded hole between addressed segments.
        case gap(Range<UInt64>)
    }
    public var kind: Kind
    /// Logical address of column 0.
    public var address: UInt64
    /// Document offset that column 0 would have (virtual: may lie before the segment start).
    public var offsetOfColumn0: Int64
    /// Columns `firstColumn ..< endColumn` contain bytes.
    public var firstColumn: Int
    public var endColumn: Int

    public func offset(ofColumn c: Int) -> Int64? {
        guard kind == .data, c >= firstColumn, c < endColumn else { return nil }
        return offsetOfColumn0 + Int64(c)
    }
}

/// Maps document offsets (file offsets) to visual rows/columns and logical addresses.
/// File offset, logical address and visual row are distinct concepts.
public protocol RowLayout {
    var bytesPerRow: Int { get }
    var rowCount: Int64 { get }
    var length: Int64 { get }
    func row(_ r: Int64) -> RowInfo
    /// Row/column of a byte boundary `offset` (0...length). EOF maps to the cell after the last byte.
    func position(of offset: Int64) -> (row: Int64, column: Int)
    /// Logical address of a document offset.
    func address(of offset: Int64) -> UInt64
    /// Document ranges that contain bytes (one per segment). Searches run per range so they never
    /// match across holes.
    var dataRanges: [Range<Int64>] { get }
    /// Largest address shown, for sizing the offset column.
    var maxAddress: UInt64 { get }
}

public extension RowLayout {
    /// Nearest byte boundary for a click at (row, column); clicks past a row's last byte map to after it.
    func nearestOffset(row r: Int64, column c: Int) -> Int64 {
        let rr = min(max(0, r), max(0, rowCount - 1))
        let info = row(rr)
        switch info.kind {
        case .gap:
            // A gap row: snap to the end of the previous segment.
            return info.offsetOfColumn0
        case .data:
            if c < info.firstColumn { return info.offsetOfColumn0 + Int64(info.firstColumn) }
            if c >= info.endColumn { return min(length, info.offsetOfColumn0 + Int64(info.endColumn)) }
            return info.offsetOfColumn0 + Int64(c)
        }
    }
}

/// Plain contiguous layout: row = offset / bytesPerRow. Always has one row past a full last row so the
/// caret can sit at EOF; an incomplete last row has no phantom cells.
public struct PlainRowLayout: RowLayout {
    public let bytesPerRow: Int
    public let length: Int64
    public let baseAddress: UInt64
    public init(length: Int64, bytesPerRow: Int, baseAddress: UInt64 = 0) {
        precondition(bytesPerRow > 0)
        self.length = length; self.bytesPerRow = bytesPerRow; self.baseAddress = baseAddress
    }
    public var rowCount: Int64 { length / Int64(bytesPerRow) + 1 }
    public func row(_ r: Int64) -> RowInfo {
        let start = r * Int64(bytesPerRow)
        let end = Int(max(0, min(Int64(bytesPerRow), length - start)))
        return RowInfo(kind: .data, address: baseAddress &+ UInt64(start), offsetOfColumn0: start, firstColumn: 0, endColumn: end)
    }
    public func position(of offset: Int64) -> (row: Int64, column: Int) {
        let o = min(max(0, offset), length)
        return (o / Int64(bytesPerRow), Int(o % Int64(bytesPerRow)))
    }
    public func address(of offset: Int64) -> UInt64 { baseAddress &+ UInt64(max(0, offset)) }
    public var dataRanges: [Range<Int64>] { [0..<length] }
    public var maxAddress: UInt64 { baseAddress &+ UInt64(length) }
}

/// Layout for addressed images (Intel HEX, S-record, memory snapshots): each segment starts on the row
/// containing its address, aligned to its column, and holes are folded into single gap rows.
public struct SegmentedRowLayout: RowLayout {
    public struct Seg: Equatable, Sendable {
        public var address: UInt64
        public var offset: Int64
        public var length: Int64
        public init(address: UInt64, offset: Int64, length: Int64) { self.address = address; self.offset = offset; self.length = length }
    }
    public let bytesPerRow: Int
    public let segments: [Seg]
    private let firstRow: [Int64]   // first visual row of each segment
    private let rowsIn: [Int64]     // data rows in each segment
    public let rowCount: Int64

    public init(segments: [Seg], bytesPerRow: Int) {
        precondition(bytesPerRow > 0)
        self.bytesPerRow = bytesPerRow
        self.segments = segments.filter { $0.length > 0 }
        var fr: [Int64] = [], ri: [Int64] = []
        var r: Int64 = 0
        let bpr = UInt64(bytesPerRow)
        for (i, s) in self.segments.enumerated() {
            let lead = s.address % bpr
            let rows = Int64((lead + UInt64(s.length) + bpr - 1) / bpr)
            fr.append(r); ri.append(rows)
            r += rows
            if i < self.segments.count - 1 { r += 1 } // gap row
        }
        firstRow = fr; rowsIn = ri
        rowCount = max(1, r)
    }

    public var length: Int64 { segments.last.map { $0.offset + $0.length } ?? 0 }
    public var dataRanges: [Range<Int64>] { segments.map { $0.offset..<($0.offset + $0.length) } }
    public var maxAddress: UInt64 { segments.last.map { $0.address + UInt64($0.length) } ?? 0 }

    private func segmentIndex(forRow r: Int64) -> Int {
        var lo = 0, hi = firstRow.count - 1
        while lo < hi { let mid = (lo + hi + 1) / 2; if firstRow[mid] <= r { lo = mid } else { hi = mid - 1 } }
        return lo
    }

    public func row(_ r: Int64) -> RowInfo {
        guard !segments.isEmpty else { return RowInfo(kind: .data, address: 0, offsetOfColumn0: 0, firstColumn: 0, endColumn: 0) }
        let i = segmentIndex(forRow: r)
        let s = segments[i]
        let k = r - firstRow[i]
        let bpr = UInt64(bytesPerRow)
        if k >= rowsIn[i] {
            let next = segments[min(i + 1, segments.count - 1)]
            return RowInfo(kind: .gap((s.address + UInt64(s.length))..<next.address), address: s.address + UInt64(s.length),
                           offsetOfColumn0: s.offset + s.length, firstColumn: 0, endColumn: 0)
        }
        let rowAddr = (s.address / bpr + UInt64(k)) * bpr
        let first = k == 0 ? Int(s.address % bpr) : 0
        let segEnd = s.address + UInt64(s.length)
        let end = Int(min(bpr, segEnd - rowAddr))
        let off0 = s.offset + Int64(bitPattern: rowAddr &- s.address)
        return RowInfo(kind: .data, address: rowAddr, offsetOfColumn0: off0, firstColumn: first, endColumn: end)
    }

    private func segmentIndex(forOffset o: Int64) -> Int {
        var lo = 0, hi = segments.count - 1
        while lo < hi { let mid = (lo + hi + 1) / 2; if segments[mid].offset <= o { lo = mid } else { hi = mid - 1 } }
        return lo
    }

    public func position(of offset: Int64) -> (row: Int64, column: Int) {
        guard !segments.isEmpty else { return (0, 0) }
        let o = min(max(0, offset), length)
        let i = segmentIndex(forOffset: o)
        let s = segments[i]
        let addr = s.address + UInt64(o - s.offset)
        let bpr = UInt64(bytesPerRow)
        var row = firstRow[i] + Int64(addr / bpr - s.address / bpr)
        var col = Int(addr % bpr)
        if o == length && col == 0 && o > s.offset { row -= 1; col = bytesPerRow } // EOF after a full row
        return (row, col)
    }

    public func address(of offset: Int64) -> UInt64 {
        guard !segments.isEmpty else { return 0 }
        let s = segments[segmentIndex(forOffset: offset)]
        return s.address + UInt64(max(0, offset - s.offset))
    }
}
