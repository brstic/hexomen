import Foundation

/// Where a piece's bytes come from.
public enum PieceSource: @unchecked Sendable {
    case base(BaseSource)
    case added(AddStore)
    case pattern(PatternBytes)

    func sameStorage(_ other: PieceSource) -> Bool {
        switch (self, other) {
        case let (.base(a), .base(b)): return a === b
        case let (.added(a), .added(b)): return a === b
        case let (.pattern(a), .pattern(b)): return a === b
        default: return false
        }
    }
}

/// A contiguous run of bytes taken from one source. For patterns `start` is the phase.
public struct Piece: @unchecked Sendable {
    public let source: PieceSource
    public let start: Int64
    public let length: Int64

    public init(source: PieceSource, start: Int64, length: Int64) {
        self.source = source; self.start = start; self.length = length
    }

    func prefix(_ n: Int64) -> Piece { Piece(source: source, start: start, length: n) }
    func suffix(from n: Int64) -> Piece { Piece(source: source, start: start + n, length: length - n) }

    /// Merges `next` onto the end of self when the bytes are contiguous in the same storage.
    func merged(with next: Piece) -> Piece? {
        guard source.sameStorage(next.source) else { return nil }
        if case let .pattern(p) = source {
            let period = Int64(p.pattern.count)
            guard (start + length) % period == next.start % period else { return nil }
            return Piece(source: source, start: start, length: length + next.length)
        }
        guard start + length == next.start else { return nil }
        return Piece(source: source, start: start, length: length + next.length)
    }

    func read(at offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws {
        switch source {
        case let .base(s): try s.read(start + offset, count: count, into: buffer)
        case let .added(s): try s.read(start + offset, count: count, into: buffer)
        case let .pattern(p): p.read(phase: start + offset, count: count, into: buffer)
        }
    }
}

/// Immutable AVL node. Trees are persistent: every edit produces a new root sharing unchanged subtrees,
/// so any root is a stable revision that background jobs can read without locks.
final class PieceNode: @unchecked Sendable {
    let piece: Piece
    let left: PieceNode?
    let right: PieceNode?
    let height: Int32
    let length: Int64   // total bytes in this subtree
    let pieceCount: Int // pieces in this subtree

    init(_ left: PieceNode?, _ piece: Piece, _ right: PieceNode?) {
        self.left = left; self.piece = piece; self.right = right
        height = 1 + max(left?.height ?? 0, right?.height ?? 0)
        let (l, o) = (left?.length ?? 0).addingReportingOverflow(piece.length)
        let (t, o2) = l.addingReportingOverflow(right?.length ?? 0)
        precondition(!o && !o2, "document length overflow")
        length = t
        pieceCount = 1 + (left?.pieceCount ?? 0) + (right?.pieceCount ?? 0)
    }
}

enum PieceTree {
    static func h(_ n: PieceNode?) -> Int32 { n?.height ?? 0 }

    static func rotateLeft(_ n: PieceNode) -> PieceNode {
        let r = n.right!
        return PieceNode(PieceNode(n.left, n.piece, r.left), r.piece, r.right)
    }
    static func rotateRight(_ n: PieceNode) -> PieceNode {
        let l = n.left!
        return PieceNode(l.left, l.piece, PieceNode(l.right, n.piece, n.right))
    }

    static func balance(_ l: PieceNode?, _ p: Piece, _ r: PieceNode?) -> PieceNode {
        let hl = h(l), hr = h(r)
        if hl > hr + 1 {
            let l = l!
            if h(l.left) >= h(l.right) { return rotateRight(PieceNode(l, p, r)) }
            return rotateRight(PieceNode(rotateLeft(l), p, r))
        }
        if hr > hl + 1 {
            let r = r!
            if h(r.right) >= h(r.left) { return rotateLeft(PieceNode(l, p, r)) }
            return rotateLeft(PieceNode(l, p, rotateRight(r)))
        }
        return PieceNode(l, p, r)
    }

    /// Joins two trees with a middle piece where all of `l` precedes `p` precedes all of `r`.
    static func join(_ l: PieceNode?, _ p: Piece, _ r: PieceNode?) -> PieceNode {
        let hl = h(l), hr = h(r)
        if hl > hr + 1, let l = l { return balance(l.left, l.piece, join(l.right, p, r)) }
        if hr > hl + 1, let r = r { return balance(join(l, p, r.left), r.piece, r.right) }
        return PieceNode(l, p, r)
    }

    static func removeFirst(_ n: PieceNode) -> (PieceNode?, Piece) {
        guard let l = n.left else { return (n.right, n.piece) }
        let (rest, first) = removeFirst(l)
        return (join(rest, n.piece, n.right), first)
    }

    static func removeLast(_ n: PieceNode) -> (PieceNode?, Piece) {
        guard let r = n.right else { return (n.left, n.piece) }
        let (rest, last) = removeLast(r)
        return (join(n.left, n.piece, rest), last)
    }

    static func concat(_ l: PieceNode?, _ r: PieceNode?) -> PieceNode? {
        guard let l = l else { return r }
        guard let r = r else { return l }
        // Coalesce the touching pieces when contiguous.
        let (lRest, last) = removeLast(l)
        let (rRest, first) = removeFirst(r)
        if let m = last.merged(with: first) { return join(lRest, m, rRest) }
        return join(join(lRest, last, nil), first, rRest)
    }

    /// Splits at byte offset `at` (0...length) into [0, at) and [at, length).
    static func split(_ n: PieceNode?, at: Int64) -> (PieceNode?, PieceNode?) {
        guard let n = n else { return (nil, nil) }
        let ll = n.left?.length ?? 0
        if at < ll {
            let (a, b) = split(n.left, at: at)
            return (a, join(b, n.piece, n.right))
        }
        let local = at - ll
        if local == 0 { return (n.left, insertFirst(n.right, n.piece)) }
        if local < n.piece.length {
            return (insertLast(n.left, n.piece.prefix(local)), insertFirst(n.right, n.piece.suffix(from: local)))
        }
        let (a, b) = split(n.right, at: local - n.piece.length)
        return (join(n.left, n.piece, a), b)
    }

    static func insertFirst(_ n: PieceNode?, _ p: Piece) -> PieceNode { join(nil, p, n) }
    static func insertLast(_ n: PieceNode?, _ p: Piece) -> PieceNode { join(n, p, nil) }

    static func build(_ pieces: ArraySlice<Piece>) -> PieceNode? {
        guard !pieces.isEmpty else { return nil }
        let mid = pieces.startIndex + pieces.count / 2
        return PieceNode(build(pieces[pieces.startIndex..<mid]), pieces[mid], build(pieces[(mid + 1)...]))
    }

    /// Visits pieces overlapping [from, to) in order, passing the piece, the in-piece offset and count.
    static func visit(_ n: PieceNode?, base: Int64, from: Int64, to: Int64,
                      _ body: (Piece, Int64, Int64, Int64) throws -> Void) rethrows {
        guard let n = n, from < to else { return }
        let ll = n.left?.length ?? 0
        let pStart = base + ll, pEnd = pStart + n.piece.length
        if from < pStart { try visit(n.left, base: base, from: from, to: min(to, pStart), body) }
        let a = max(from, pStart), b = min(to, pEnd)
        if a < b { try body(n.piece, a - pStart, b - a, a) }
        if to > pEnd { try visit(n.right, base: pEnd, from: max(from, pEnd), to: to, body) }
    }
}

/// An immutable document revision: a balanced tree of pieces. Copying is O(1).
/// Conforms to `ByteReader`, so search, analysis, compare and export can run on a captured revision.
public struct PieceTable: ByteReader, @unchecked Sendable {
    let root: PieceNode?

    init(root: PieceNode?) { self.root = root }
    public init() { root = nil }
    public init(source: BaseSource) {
        root = source.length > 0 ? PieceNode(nil, Piece(source: .base(source), start: 0, length: source.length), nil) : nil
    }
    public init(bytes: [UInt8], store: AddStore) throws {
        if bytes.isEmpty { root = nil; return }
        let start = try store.append(bytes)
        root = PieceNode(nil, Piece(source: .added(store), start: start, length: Int64(bytes.count)), nil)
    }

    public var count: Int64 { root?.length ?? 0 }
    public var pieceCount: Int { root?.pieceCount ?? 0 }
    public var height: Int { Int(root?.height ?? 0) }

    /// Identity used for dirty tracking: equal identity means equal content.
    public func isSameRevision(as other: PieceTable) -> Bool { root === other.root }

    public func read(_ range: Range<Int64>, into buffer: UnsafeMutableRawBufferPointer) throws {
        guard range.lowerBound >= 0, range.upperBound <= count, buffer.count >= range.count else {
            throw ByteSourceError.outOfBounds(offset: range.upperBound, length: count)
        }
        let base = buffer.baseAddress
        try PieceTree.visit(root, base: 0, from: range.lowerBound, to: range.upperBound) { piece, inPiece, n, abs in
            try piece.read(at: inPiece, count: Int(n), into: base! + Int(abs - range.lowerBound))
        }
    }

    /// Reads bytes and marks which ones do not come from `baseline` (i.e. were typed, pasted or filled).
    public func readMarked(_ range: Range<Int64>, baseline: BaseSource?) throws -> (bytes: [UInt8], changed: [Bool]) {
        let n = Int(range.count)
        var bytes = [UInt8](repeating: 0, count: n)
        var changed = [Bool](repeating: false, count: n)
        try bytes.withUnsafeMutableBytes { buf in
            try PieceTree.visit(root, base: 0, from: range.lowerBound, to: range.upperBound) { piece, inPiece, c, abs in
                let o = Int(abs - range.lowerBound)
                try piece.read(at: inPiece, count: Int(c), into: buf.baseAddress! + o)
                var isBase = false
                if case let .base(s) = piece.source, s === baseline { isBase = true }
                if !isBase { for k in o..<(o + Int(c)) { changed[k] = true } }
            }
        }
        return (bytes, changed)
    }

    /// Returns the ranges of the document whose bytes are not from `baseline`.
    public func changedRanges(baseline: BaseSource?, limit: Int = 100_000) -> [Range<Int64>] {
        var out: [Range<Int64>] = []
        PieceTree.visit(root, base: 0, from: 0, to: count) { piece, _, n, abs in
            if case let .base(s) = piece.source, s === baseline { return }
            if let last = out.last, last.upperBound == abs { out[out.count - 1] = last.lowerBound..<(abs + n) }
            else if out.count < limit { out.append(abs..<(abs + n)) }
        }
        return out
    }

    /// Replaces `range` with the given pieces and returns the new revision. The receiver is unchanged.
    public func replacing(_ range: Range<Int64>, with pieces: [Piece]) -> PieceTable {
        precondition(range.lowerBound >= 0 && range.upperBound <= count, "replace range out of bounds")
        let (left, rest) = PieceTree.split(root, at: range.lowerBound)
        let (_, right) = PieceTree.split(rest, at: range.length)
        var middle: PieceNode? = nil
        var pending: Piece? = nil
        for p in pieces where p.length > 0 {
            if let q = pending, let m = q.merged(with: p) { pending = m; continue }
            if let q = pending { middle = PieceTree.insertLast(middle, q) }
            pending = p
        }
        if let q = pending { middle = PieceTree.insertLast(middle, q) }
        return PieceTable(root: PieceTree.concat(PieceTree.concat(left, middle), right))
    }

    /// The pieces covering `range` (for copying a region of a revision into another, e.g. undo-safe cut/paste).
    public func pieces(in range: Range<Int64>) -> [Piece] {
        var out: [Piece] = []
        PieceTree.visit(root, base: 0, from: range.lowerBound, to: range.upperBound) { piece, inPiece, n, _ in
            out.append(Piece(source: piece.source, start: piece.start + inPiece, length: n))
        }
        return out
    }

    /// Debug check of AVL and length invariants.
    func validate() -> Bool {
        func check(_ n: PieceNode?) -> (ok: Bool, h: Int32, len: Int64) {
            guard let n = n else { return (true, 0, 0) }
            let l = check(n.left), r = check(n.right)
            let ok = l.ok && r.ok && abs(l.h - r.h) <= 1 && n.height == 1 + max(l.h, r.h)
                && n.length == l.len + r.len + n.piece.length && n.piece.length > 0
            return (ok, n.height, n.length)
        }
        return check(root).ok
    }
}
