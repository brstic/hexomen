import Foundation

/// A byte pattern to search for. Each position matches `bytes[i]` or, when present, `alternates[i]`
/// (used for case-insensitive text search).
public struct SearchNeedle: Equatable, Sendable {
    public var bytes: [UInt8]
    public var alternates: [UInt8]?
    public var description: String
    public init(bytes: [UInt8], alternates: [UInt8]? = nil, description: String = "") {
        self.bytes = bytes; self.alternates = alternates; self.description = description
    }
    public var count: Int { bytes.count }

    @inline(__always) public func matches(_ p: UnsafePointer<UInt8>) -> Bool {
        if let alt = alternates {
            for i in 0..<bytes.count where p[i] != bytes[i] && p[i] != alt[i] { return false }
        } else {
            for i in 0..<bytes.count where p[i] != bytes[i] { return false }
        }
        return true
    }
}

public enum TextSearchEncoding: Hashable, Sendable {
    case codePage(SingleByteCodePage)
    case utf8
    case utf16LE
    case utf16BE

    public var displayName: String {
        switch self {
        case let .codePage(c): return c.displayName
        case .utf8: return "UTF-8"
        case .utf16LE: return "UTF-16 LE"
        case .utf16BE: return "UTF-16 BE"
        }
    }
    public static var all: [TextSearchEncoding] {
        SingleByteCodePage.allCases.map { .codePage($0) } + [.utf8, .utf16LE, .utf16BE]
    }
}

public enum IntegerWidth: Int, CaseIterable, Sendable { case w8 = 1, w16 = 2, w32 = 4, w64 = 8 }

public enum SearchBuildError: Error, Equatable, CustomStringConvertible {
    case empty
    case unrepresentable(Character, String)
    case invalidHex(String)
    case invalidNumber(String)
    case outOfRange(String)
    public var description: String {
        switch self {
        case .empty: return "Enter something to search for."
        case let .unrepresentable(c, e): return "“\(c)” cannot be represented in \(e). Choose another encoding."
        case let .invalidHex(m): return m
        case let .invalidNumber(s): return "“\(s)” is not a valid number."
        case let .outOfRange(m): return m
        }
    }
}

/// Builds search needles from user input.
///
/// Case matching rules: for single-byte code pages a letter matches its upper/lower-case counterpart
/// when both are representable in that code page. For UTF-8 and UTF-16, case-insensitive matching folds
/// ASCII letters only (A–Z / a–z); other characters must match exactly. Integer and floating-point
/// searches compare exact bit patterns: +0 and −0 are different, and a NaN only matches the identical
/// NaN payload.
public enum NeedleBuilder {
    public static func text(_ s: String, encoding: TextSearchEncoding, matchCase: Bool) -> Result<SearchNeedle, SearchBuildError> {
        guard !s.isEmpty else { return .failure(.empty) }
        var bytes: [UInt8] = [], alt: [UInt8] = []
        func addASCIIFolded(_ unit: [UInt8], letter: UInt8?) {
            bytes += unit
            if let l = letter, !matchCase, l < 0x80, let ch = Optional(Character(UnicodeScalar(l))), ch.isLetter {
                let other = ch.isUppercase ? ch.lowercased() : ch.uppercased()
                let o = other.unicodeScalars.first!.value
                var a = unit
                // the ASCII byte inside the unit is the one equal to `l`
                if let idx = a.firstIndex(of: l) { a[idx] = UInt8(o) }
                alt += a
            } else { alt += unit }
        }
        switch encoding {
        case let .codePage(cp):
            for ch in s {
                guard let b = cp.encode(ch) else { return .failure(.unrepresentable(ch, cp.displayName)) }
                bytes.append(b)
                var a = b
                if !matchCase, ch.isLetter {
                    let other = ch.isUppercase ? ch.lowercased() : ch.uppercased()
                    if other.count == 1, let ob = cp.encode(Character(other)) { a = ob }
                }
                alt.append(a)
            }
        case .utf8:
            for scalar in s.unicodeScalars {
                let unit = Array(String(scalar).utf8)
                addASCIIFolded(unit, letter: scalar.isASCII ? UInt8(scalar.value) : nil)
            }
        case .utf16LE, .utf16BE:
            for scalar in s.unicodeScalars {
                var unit: [UInt8] = []
                for cu in String(scalar).utf16 {
                    unit += encoding == .utf16LE ? [UInt8(cu & 0xFF), UInt8(cu >> 8)] : [UInt8(cu >> 8), UInt8(cu & 0xFF)]
                }
                addASCIIFolded(unit, letter: scalar.isASCII ? UInt8(scalar.value) : nil)
            }
        }
        let needsAlt = alt != bytes
        return .success(SearchNeedle(bytes: bytes, alternates: needsAlt ? alt : nil, description: "“\(s)” (\(encoding.displayName)\(matchCase ? "" : ", any case"))"))
    }

    public static func hex(_ s: String) -> Result<SearchNeedle, SearchBuildError> {
        switch NumberParser.parseHexBytes(s) {
        case let .success(b):
            guard !b.isEmpty else { return .failure(.empty) }
            return .success(SearchNeedle(bytes: b, description: b.map { String(format: "%02X", $0) }.joined(separator: " ")))
        case let .failure(e): return .failure(.invalidHex(e.description))
        }
    }

    public static func integer(_ s: String, width: IntegerWidth, signed: Bool, bigEndian: Bool) -> Result<SearchNeedle, SearchBuildError> {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return .failure(.empty) }
        let bits = width.rawValue * 8
        var raw: UInt64
        let neg = t.hasPrefix("-")
        let body = neg ? String(t.dropFirst()) : t
        let lower = body.lowercased()
        let mag: UInt64?
        if lower.hasPrefix("0x") { mag = UInt64(lower.dropFirst(2), radix: 16) } else { mag = UInt64(body, radix: 10) }
        guard let m = mag else { return .failure(.invalidNumber(s)) }
        let maxU: UInt64 = bits == 64 ? .max : (1 << UInt64(bits)) - 1
        if neg {
            guard signed else { return .failure(.outOfRange("Negative values need a signed type.")) }
            let limit: UInt64 = 1 << UInt64(bits - 1)
            guard m <= limit else { return .failure(.outOfRange("\(s) does not fit in a signed \(bits)-bit integer.")) }
            raw = (0 &- m) & maxU
        } else {
            let limit: UInt64 = signed && !lower.hasPrefix("0x") ? (1 << UInt64(bits - 1)) - 1 : maxU
            guard m <= limit else { return .failure(.outOfRange("\(s) does not fit in \(signed ? "a signed" : "an unsigned") \(bits)-bit integer.")) }
            raw = m
        }
        var b: [UInt8] = []
        for i in 0..<width.rawValue { b.append(UInt8((raw >> UInt64(8 * i)) & 0xFF)) }
        if bigEndian { b.reverse() }
        return .success(SearchNeedle(bytes: b, description: "\(s) (\(signed ? "Int" : "UInt")\(bits) \(bigEndian ? "BE" : "LE"))"))
    }

    public static func float(_ s: String, double: Bool, bigEndian: Bool) -> Result<SearchNeedle, SearchBuildError> {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return .failure(.empty) }
        var b: [UInt8]
        if double {
            let v: Double? = t == "nan" ? .nan : t == "inf" || t == "+inf" ? .infinity : t == "-inf" ? -.infinity : Double(t)
            guard let d = v else { return .failure(.invalidNumber(s)) }
            let bits = d.bitPattern
            b = (0..<8).map { UInt8((bits >> UInt64(8 * $0)) & 0xFF) }
        } else {
            let v: Float? = t == "nan" ? .nan : t == "inf" || t == "+inf" ? .infinity : t == "-inf" ? -.infinity : Float(t)
            guard let f = v else { return .failure(.invalidNumber(s)) }
            if let d = Double(t), d.isFinite, !Float(d).isFinite { return .failure(.outOfRange("\(s) is out of the Float32 range.")) }
            let bits = f.bitPattern
            b = (0..<4).map { UInt8((bits >> UInt32(8 * $0)) & 0xFF) }
        }
        if bigEndian { b.reverse() }
        return .success(SearchNeedle(bytes: b, description: "\(s) (\(double ? "Float64" : "Float32") \(bigEndian ? "BE" : "LE"))"))
    }
}

public struct SearchHit: Equatable, Sendable {
    public var offset: Int64
    public var length: Int64
}

/// Streaming searcher over any `ByteReader`. Chunks overlap by `needle.count - 1` bytes and each start
/// position is examined only in the chunk that owns it, so a match crossing a chunk boundary is found
/// exactly once.
public enum ByteSearcher {
    public static var defaultChunkSize = 1 << 20

    /// All match start positions in `ranges` (every position, including overlapping matches — the
    /// same set Find Next visits repeatedly). Stops after `limit` hits.
    public static func findAll(_ needle: SearchNeedle, in reader: any ByteReader, ranges: [Range<Int64>]? = nil,
                               limit: Int = 100_000, chunkSize: Int = defaultChunkSize,
                               cancel: CancellationToken? = nil, progress: ((Int64, Int64) -> Void)? = nil) throws -> (hits: [SearchHit], truncated: Bool) {
        var out: [SearchHit] = []
        let rs = ranges ?? [0..<reader.count]
        let total = rs.reduce(Int64(0)) { $0 + $1.length }
        var doneBefore: Int64 = 0
        for r in rs {
            var stop = false
            try scanForward(needle, reader: reader, range: r, chunkSize: chunkSize, cancel: cancel,
                            progress: { d, _ in progress?(doneBefore + d, total) }) { off in
                if out.count >= limit { stop = true; return false }
                out.append(SearchHit(offset: off, length: Int64(needle.count)))
                return true
            }
            doneBefore += r.length
            if stop || out.count >= limit { return (out, true) }
        }
        return (out, false)
    }

    /// Non-overlapping matches scanning left to right (used by Replace All).
    public static func findNonOverlapping(_ needle: SearchNeedle, in reader: any ByteReader, ranges: [Range<Int64>]? = nil,
                                          chunkSize: Int = defaultChunkSize, cancel: CancellationToken? = nil,
                                          progress: ((Int64, Int64) -> Void)? = nil) throws -> [SearchHit] {
        var out: [SearchHit] = []
        for r in ranges ?? [0..<reader.count] {
            var nextAllowed = r.lowerBound
            try scanForward(needle, reader: reader, range: r, chunkSize: chunkSize, cancel: cancel, progress: progress) { off in
                if off >= nextAllowed {
                    out.append(SearchHit(offset: off, length: Int64(needle.count)))
                    nextAllowed = off + Int64(needle.count)
                }
                return true
            }
        }
        return out
    }

    /// First match starting at or after `from` within `range`.
    public static func findNext(_ needle: SearchNeedle, in reader: any ByteReader, from: Int64, range: Range<Int64>? = nil,
                                chunkSize: Int = defaultChunkSize, cancel: CancellationToken? = nil) throws -> SearchHit? {
        let r = range ?? 0..<reader.count
        let start = max(from, r.lowerBound)
        guard start < r.upperBound else { return nil }
        var hit: SearchHit?
        try scanForward(needle, reader: reader, range: start..<r.upperBound, chunkSize: chunkSize, cancel: cancel, progress: nil) { off in
            hit = SearchHit(offset: off, length: Int64(needle.count)); return false
        }
        return hit
    }

    /// Last match starting at or before `from` (a start offset) within `range`.
    public static func findPrevious(_ needle: SearchNeedle, in reader: any ByteReader, from: Int64, range: Range<Int64>? = nil,
                                    chunkSize: Int = defaultChunkSize, cancel: CancellationToken? = nil) throws -> SearchHit? {
        let r = range ?? 0..<reader.count
        let n = Int64(needle.count)
        guard n > 0 else { return nil }
        // Candidate starts lie in [r.lower, min(from, r.upper - n)]
        let lastStart = min(from, r.upperBound - n)
        guard lastStart >= r.lowerBound else { return nil }
        let size = Int64(max(1, chunkSize))
        var ownedEnd = lastStart + 1 // exclusive end of start positions owned by this chunk
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(size + n), alignment: 16)
        defer { buffer.deallocate() }
        while ownedEnd > r.lowerBound {
            try cancel?.check()
            let ownedStart = max(r.lowerBound, ownedEnd - size)
            let readEnd = ownedEnd - 1 + n
            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<Int(readEnd - ownedStart)])
            try reader.read(ownedStart..<readEnd, into: slice)
            let p = slice.baseAddress!.assumingMemoryBound(to: UInt8.self)
            var i = Int(ownedEnd - ownedStart) - 1
            while i >= 0 {
                if needle.matches(p + i) { return SearchHit(offset: ownedStart + Int64(i), length: n) }
                i -= 1
            }
            ownedEnd = ownedStart
        }
        return nil
    }

    /// Core forward scanner. `onMatch` returns false to stop.
    static func scanForward(_ needle: SearchNeedle, reader: any ByteReader, range: Range<Int64>, chunkSize: Int,
                            cancel: CancellationToken?, progress: ((Int64, Int64) -> Void)?,
                            onMatch: (Int64) throws -> Bool) throws {
        let n = Int64(needle.count)
        guard n > 0, range.length >= n else { return }
        let lastStart = range.upperBound - n
        let size = Int64(max(1, chunkSize))
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(size + n), alignment: 16)
        defer { buffer.deallocate() }
        var ownedStart = range.lowerBound
        let first = needle.bytes[0]
        let firstAlt = needle.alternates?[0] ?? first
        while ownedStart <= lastStart {
            try cancel?.check()
            let ownedEnd = min(lastStart + 1, ownedStart + size)
            let readEnd = ownedEnd - 1 + n
            let count = Int(readEnd - ownedStart)
            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<count])
            try reader.read(ownedStart..<readEnd, into: slice)
            let p = slice.baseAddress!.assumingMemoryBound(to: UInt8.self)
            let owned = Int(ownedEnd - ownedStart)
            var i = 0
            while i < owned {
                if first == firstAlt {
                    guard let q = memchr(p + i, Int32(first), owned - i) else { break }
                    i = q.assumingMemoryBound(to: UInt8.self) - p
                } else if p[i] != first && p[i] != firstAlt { i += 1; continue }
                if needle.matches(p + i) {
                    if try !onMatch(ownedStart + Int64(i)) { return }
                }
                i += 1
            }
            ownedStart = ownedEnd
            progress?(ownedStart - range.lowerBound, range.length)
        }
    }
}

public enum ReplaceError: Error, Equatable, CustomStringConvertible {
    case staleRevision
    public var description: String { "The document changed since the search ran. Search again before replacing." }
}

public extension ByteDocumentModel {
    /// Replaces every non-overlapping match found in the given revision as one undo unit. If `revision`
    /// no longer matches the current one, nothing is changed. Cancellation before commit leaves the
    /// document untouched. Returns the number of replacements.
    @discardableResult
    func replaceAll(_ needle: SearchNeedle, with replacement: [UInt8], ranges: [Range<Int64>]? = nil,
                    expectedRevision: Int? = nil, cancel: CancellationToken? = nil,
                    progress: ((Int64, Int64) -> Void)? = nil, selection: ByteSelection) throws -> Int {
        let snap = snapshot()
        if let e = expectedRevision, e != snap.revision { throw ReplaceError.staleRevision }
        let hits = try ByteSearcher.findNonOverlapping(needle, in: snap.table, ranges: ranges, cancel: cancel, progress: progress)
        try cancel?.check()
        return try applyReplacements(hits, needleCount: needle.count, replacement: replacement, expectedRevision: snap.revision, selection: selection)
    }

    /// Applies replacement hits found on revision `expectedRevision` as one undo unit (main thread).
    /// Refuses stale hits: if the document changed since the scan, nothing is replaced.
    @discardableResult
    func applyReplacements(_ hits: [SearchHit], needleCount: Int, replacement: [UInt8], expectedRevision: Int, selection: ByteSelection) throws -> Int {
        guard revision == expectedRevision else { throw ReplaceError.staleRevision }
        guard !hits.isEmpty else { return 0 }
        // Apply from the end so earlier offsets stay valid; one perform == one undo unit.
        let steps = hits.reversed().map { EditStep(range: $0.offset..<($0.offset + $0.length), content: .bytes(replacement),
                                                   bookmarks: replacement.count == needleCount ? .keepOverwritten : .removeReplaced) }
        let newLength = length - Int64(hits.count) * Int64(needleCount - replacement.count)
        try perform(steps, actionName: "Replace All", selectionBefore: selection, selectionAfter: selection.clamped(to: newLength))
        return hits.count
    }

    /// Replaces a single match if it is still present at the given offset in the current revision.
    @discardableResult
    func replaceOne(_ needle: SearchNeedle, at offset: Int64, with replacement: [UInt8], selection: ByteSelection) throws -> ByteSelection {
        let r = offset..<(offset + Int64(needle.count))
        guard r.upperBound <= length else { throw ReplaceError.staleRevision }
        var current = try table.bytes(r)
        guard current.withUnsafeMutableBufferPointer({ needle.matches(UnsafePointer($0.baseAddress!)) }) else { throw ReplaceError.staleRevision }
        let after = ByteSelection(range: offset..<(offset + Int64(replacement.count)))
        try perform([EditStep(range: r, content: .bytes(replacement), bookmarks: replacement.count == needle.count ? .keepOverwritten : .removeReplaced)],
                    actionName: "Replace", selectionBefore: selection, selectionAfter: after)
        return after
    }
}
