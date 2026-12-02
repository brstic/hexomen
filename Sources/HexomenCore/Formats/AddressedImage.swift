import Foundation

// MARK: - Model

/// A contiguous run of bytes at an absolute address.
public struct Segment: Equatable, Sendable {
    public var address: UInt64
    public var bytes: [UInt8]

    public init(address: UInt64, bytes: [UInt8]) {
        self.address = address
        self.bytes = bytes
    }

    /// Exclusive end address.
    public var endAddress: UInt64 { address + UInt64(bytes.count) }
    public var range: Range<UInt64> { address..<endAddress }
}

/// A sparse memory image as described by Intel HEX / Motorola S-record files.
///
/// Invariants (established by `init(segments:startAddress:header:)` and `AddressedImageBuilder`):
/// segments are sorted by address, never overlap, are never empty, and adjacent segments are merged.
public struct AddressedImage: Equatable, Sendable {
    public private(set) var segments: [Segment]
    /// Execution start address (Intel 03/05 records, S-record S7/S8/S9). Independent of the first data address.
    public var startAddress: UInt64?
    /// Optional S0 header payload.
    public var header: [UInt8]?

    public init() {
        segments = []
    }

    /// Creates an image from arbitrary segments. Segments are sorted and merged; where they overlap,
    /// later segments in the array win.
    public init(segments: [Segment], startAddress: UInt64? = nil, header: [UInt8]? = nil) {
        self.startAddress = startAddress
        self.header = header
        let nonEmpty = segments.filter { !$0.bytes.isEmpty }
        let alreadyNormal = zip(nonEmpty, nonEmpty.dropFirst()).allSatisfy { $0.endAddress < $1.address }
        if alreadyNormal {
            self.segments = nonEmpty
        } else {
            var builder = AddressedImageBuilder(policy: .keepLast)
            for s in nonEmpty { try? builder.add(address: s.address, bytes: s.bytes, line: 0) }
            self.segments = builder.buildSegments()
        }
    }

    public var isEmpty: Bool { segments.isEmpty }
    /// Lowest data address, or nil when the image has no data.
    public var lowestAddress: UInt64? { segments.first?.address }
    /// Exclusive end of the highest data byte, or nil when the image has no data.
    public var endAddress: UInt64? { segments.last?.endAddress }
    /// Number of data bytes (excluding holes).
    public var dataByteCount: UInt64 { segments.reduce(0) { $0 + UInt64($1.bytes.count) } }

    /// Holes between consecutive segments.
    public var gaps: [Range<UInt64>] {
        zip(segments, segments.dropFirst()).map { $0.endAddress..<$1.address }
    }

    /// Returns the byte at `address`, or nil when it lies in a hole.
    public func byte(at address: UInt64) -> UInt8? {
        guard let i = segmentIndex(containing: address) else { return nil }
        let s = segments[i]
        return s.bytes[Int(address - s.address)]
    }

    /// Index of the segment containing `address`.
    func segmentIndex(containing address: UInt64) -> Int? {
        var lo = 0, hi = segments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if segments[mid].endAddress <= address { lo = mid + 1 } else { hi = mid }
        }
        return lo < segments.count && segments[lo].address <= address ? lo : nil
    }

    /// Index of the first segment whose end is beyond `address`.
    func firstSegmentIndex(endingAfter address: UInt64) -> Int {
        var lo = 0, hi = segments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if segments[mid].endAddress <= address { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

// MARK: - Issues & errors

/// Non-fatal observations and data conflicts found while importing.
public enum ImportIssue: Equatable, Sendable, CustomStringConvertible {
    /// A byte at `address` was defined twice with different values. `line` is the 1-based line of the later record.
    case conflict(address: UInt64, existing: UInt8, new: UInt8, line: Int)
    /// A tolerated irregularity (e.g. S-record termination type that does not match the data records).
    case warning(line: Int, message: String)

    public var description: String {
        switch self {
        case let .conflict(a, e, n, l):
            return String(format: "Line %d: address 0x%llX already holds 0x%02X, record wants 0x%02X.", l, a, e, n)
        case let .warning(l, m):
            return l > 0 ? "Line \(l): \(m)" : m
        }
    }
}

/// How the builder resolves bytes that are defined more than once with different values.
public enum ConflictPolicy: Sendable, CaseIterable {
    /// Collect conflicts and make `build()` throw `AddressConflictError` so the UI can ask the user.
    case fail
    /// The first definition (in input order) wins; conflicts are still reported as issues.
    case keepFirst
    /// The last definition (in input order) wins; conflicts are still reported as issues.
    case keepLast
}

/// Thrown by `AddressedImageBuilder.build()` (and the parsers) under `ConflictPolicy.fail`.
public struct AddressConflictError: Error, Equatable, CustomStringConvertible {
    /// The first conflicts (capped at `AddressedImageBuilder.maxRecordedIssues`).
    public var conflicts: [ImportIssue]
    /// Total number of conflicting bytes.
    public var totalCount: Int
    public var description: String {
        "\(totalCount) byte(s) are defined more than once with different values. First: \(conflicts.first?.description ?? "-")"
    }
}

/// A syntax or semantic error in a record file. `line` is 1-based.
public struct FormatError: Error, Equatable, CustomStringConvertible {
    public var line: Int
    public var message: String
    public init(line: Int, message: String) {
        self.line = line
        self.message = message
    }
    public var description: String { "Line \(line): \(message)" }
}

/// Errors raised while exporting an image to a record format.
public enum ImageExportError: Error, Equatable, CustomStringConvertible {
    case addressOutOfRange(address: UInt64, limit: UInt64, format: String)
    case invalidBytesPerRecord(Int, maximum: Int)
    case startAddressNotRepresentable(address: UInt64, format: String)
    case headerTooLong(Int, maximum: Int)

    public var description: String {
        switch self {
        case let .addressOutOfRange(a, l, f):
            return String(format: "Address 0x%llX is beyond the %@ range (limit 0x%llX).", a, f, l)
        case let .invalidBytesPerRecord(n, m):
            return "Bytes per record must be between 1 and \(m) (got \(n))."
        case let .startAddressNotRepresentable(a, f):
            return String(format: "Start address 0x%llX cannot be stored in %@.", a, f)
        case let .headerTooLong(n, m):
            return "Header is \(n) bytes; at most \(m) fit in one record."
        }
    }
}

/// Result of a successful import.
public struct ImportResult: Equatable, Sendable {
    public var image: AddressedImage
    /// Warnings and (under keepFirst/keepLast) resolved conflicts, capped.
    public var issues: [ImportIssue]
}

/// Line ending used by text exports.
public enum LineEnding: String, Sendable, CaseIterable {
    case lf = "\n"
    case crlf = "\r\n"
}

// MARK: - Builder

/// Accumulates records in any order into a normalized `AddressedImage`.
///
/// Storage is sparse (4 KiB pages with presence bitmaps), so memory is proportional to the data
/// actually present, not to the address span.
public struct AddressedImageBuilder {
    public static let maxRecordedIssues = 1000
    static let pageShift: UInt64 = 12
    static let pageSize = 1 << 12

    struct Page {
        var data = [UInt8](repeating: 0, count: AddressedImageBuilder.pageSize)
        var present = [UInt64](repeating: 0, count: AddressedImageBuilder.pageSize / 64)
    }

    public var policy: ConflictPolicy
    public var startAddress: UInt64?
    public var header: [UInt8]?
    public private(set) var issues: [ImportIssue] = []
    public private(set) var conflictCount = 0
    private var pages: [UInt64: Page] = [:]

    public init(policy: ConflictPolicy = .fail) {
        self.policy = policy
    }

    /// Records a non-fatal warning.
    public mutating func warn(line: Int, _ message: String) {
        if issues.count < Self.maxRecordedIssues { issues.append(.warning(line: line, message: message)) }
    }

    /// Adds `bytes` at `address`. Identical re-definitions coalesce silently; differing ones are conflicts.
    public mutating func add(address: UInt64, bytes: [UInt8], line: Int) throws {
        guard !bytes.isEmpty else { return }
        guard address <= UInt64.max - UInt64(bytes.count) else {
            throw FormatError(line: line, message: "Record extends beyond the 64-bit address space.")
        }
        var i = 0
        while i < bytes.count {
            let addr = address + UInt64(i)
            let key = addr >> Self.pageShift
            let start = Int(addr & UInt64(Self.pageSize - 1))
            let n = min(Self.pageSize - start, bytes.count - i)
            var page = pages.removeValue(forKey: key) ?? Page()
            for j in 0..<n {
                let off = start + j
                let value = bytes[i + j]
                let word = off >> 6, bit = UInt64(1) << UInt64(off & 63)
                if page.present[word] & bit != 0 {
                    let existing = page.data[off]
                    if existing != value {
                        conflictCount += 1
                        if issues.count < Self.maxRecordedIssues {
                            issues.append(.conflict(address: addr + UInt64(j), existing: existing, new: value, line: line))
                        }
                        if policy == .keepLast { page.data[off] = value }
                    }
                } else {
                    page.present[word] |= bit
                    page.data[off] = value
                }
            }
            pages[key] = page
            i += n
        }
    }

    /// Builds the image. Throws `AddressConflictError` under `.fail` when any conflict occurred.
    public func build() throws -> AddressedImage {
        if policy == .fail && conflictCount > 0 {
            throw AddressConflictError(conflicts: issues.filter {
                if case .conflict = $0 { return true } else { return false }
            }, totalCount: conflictCount)
        }
        return AddressedImage(normalized: buildSegments(), startAddress: startAddress, header: header)
    }

    func buildSegments() -> [Segment] {
        var result: [Segment] = []
        var current: Segment?
        for key in pages.keys.sorted() {
            let page = pages[key]!
            let base = key << Self.pageShift
            for word in 0..<page.present.count {
                let bits = page.present[word]
                if bits == 0 { continue }
                let wordBase = word * 64
                if bits == UInt64.max {
                    append(base + UInt64(wordBase), page.data[wordBase..<(wordBase + 64)], &current, &result)
                    continue
                }
                for b in 0..<64 where bits & (UInt64(1) << UInt64(b)) != 0 {
                    let off = wordBase + b
                    append(base + UInt64(off), page.data[off..<(off + 1)], &current, &result)
                }
            }
        }
        if let c = current { result.append(c) }
        return result
    }

    private func append(_ address: UInt64, _ bytes: ArraySlice<UInt8>, _ current: inout Segment?, _ result: inout [Segment]) {
        if var c = current, c.endAddress == address {
            c.bytes.append(contentsOf: bytes)
            current = c
        } else {
            if let c = current { result.append(c) }
            current = Segment(address: address, bytes: Array(bytes))
        }
    }
}

extension AddressedImage {
    /// Trusted initializer for already-normalized segments.
    init(normalized: [Segment], startAddress: UInt64?, header: [UInt8]?) {
        segments = normalized
        self.startAddress = startAddress
        self.header = header
    }
}

// MARK: - Flattening

/// Describes the raw binary produced by flattening an image into the window `base..<end`.
public struct FlattenPlan: Equatable, Sendable {
    public var base: UInt64
    /// Exclusive end address.
    public var end: UInt64
    public var fill: UInt8
    /// Output size in bytes (`end - base`).
    public var size: UInt64
    /// Data bytes inside the window.
    public var dataByteCount: UInt64
    /// Bytes inside the window that come from holes (written as `fill`).
    public var fillByteCount: UInt64
    /// Data bytes outside the window that will be dropped.
    public var droppedByteCount: UInt64
}

public enum FlattenError: Error, Equatable, CustomStringConvertible {
    case tooLargeForMemory(size: UInt64, limit: UInt64)
    public var description: String {
        switch self {
        case let .tooLargeForMemory(s, l): return "Flattened image is \(s) bytes, more than the in-memory limit of \(l) bytes. Save it to a file instead."
        }
    }
}

extension AddressedImage {
    /// Plans a flat binary covering `base..<end` (end is exclusive; clamped to at least `base`).
    public func flattened(base: UInt64, end: UInt64, fill: UInt8 = 0xFF) -> FlattenPlan {
        let end = max(end, base)
        var inside: UInt64 = 0
        for s in segments {
            let lo = max(s.address, base), hi = min(s.endAddress, end)
            if hi > lo { inside += hi - lo }
        }
        return FlattenPlan(base: base, end: end, fill: fill, size: end - base,
                           dataByteCount: inside, fillByteCount: (end - base) - inside,
                           droppedByteCount: dataByteCount - inside)
    }

    /// Plans a flat binary from the lowest to the highest data address.
    public func flattened(fill: UInt8 = 0xFF) -> FlattenPlan {
        flattened(base: lowestAddress ?? 0, end: endAddress ?? 0, fill: fill)
    }

    /// Streams the flattened bytes in chunks of at most `chunkSize`.
    public func writeFlattened(_ plan: FlattenPlan,
                               chunkSize: Int = 1 << 20,
                               cancel: CancellationToken? = nil,
                               progress: ((Int64, Int64) -> Void)? = nil,
                               sink: (UnsafeRawBufferPointer) throws -> Void) throws {
        let size = max(1, chunkSize)
        var buffer = [UInt8](repeating: plan.fill, count: size)
        var pos = plan.base
        var index = firstSegmentIndex(endingAfter: plan.base)
        while pos < plan.end {
            try cancel?.check()
            let n = Int(min(UInt64(size), plan.end - pos))
            let chunkEnd = pos + UInt64(n)
            for k in 0..<n { buffer[k] = plan.fill }
            var i = index
            while i < segments.count, segments[i].address < chunkEnd {
                let s = segments[i]
                let lo = max(s.address, pos), hi = min(s.endAddress, chunkEnd)
                if hi > lo {
                    let srcStart = Int(lo - s.address)
                    let dstStart = Int(lo - pos)
                    let count = Int(hi - lo)
                    buffer.withUnsafeMutableBufferPointer { dst in
                        s.bytes.withUnsafeBufferPointer { src in
                            _ = UnsafeMutableBufferPointer(rebasing: dst[dstStart..<(dstStart + count)])
                                .initialize(from: src[srcStart..<(srcStart + count)])
                        }
                    }
                }
                if s.endAddress <= chunkEnd { i += 1 } else { break }
            }
            index = i
            try buffer.withUnsafeBytes { try sink(UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
            pos = chunkEnd
            progress?(Int64(pos - plan.base), Int64(plan.size))
        }
    }

    /// Writes the flattened bytes to `handle` at its current position.
    public func writeFlattened(_ plan: FlattenPlan, to handle: FileHandle,
                               cancel: CancellationToken? = nil,
                               progress: ((Int64, Int64) -> Void)? = nil) throws {
        try writeFlattened(plan, cancel: cancel, progress: progress) { chunk in
            try handle.write(contentsOf: Data(chunk))
        }
    }

    /// Returns the flattened bytes in memory. Throws when the plan exceeds `limit`.
    public func flattenedBytes(_ plan: FlattenPlan, limit: UInt64 = 64 << 20) throws -> [UInt8] {
        guard plan.size <= limit else { throw FlattenError.tooLargeForMemory(size: plan.size, limit: limit) }
        var out: [UInt8] = []
        out.reserveCapacity(Int(plan.size))
        try writeFlattened(plan) { out.append(contentsOf: $0) }
        return out
    }
}

// MARK: - Shared record-file helpers

enum RecordText {
    static let maxLineLength = 4096

    /// Splits the reader into lines (LF, CRLF or lone CR) and calls `body` with the 1-based line number
    /// and the raw line bytes (without terminator, surrounding spaces/tabs trimmed).
    static func forEachLine(reader: any ByteReader,
                            cancel: CancellationToken?,
                            progress: ((Int64, Int64) -> Void)?,
                            _ body: (Int, [UInt8]) throws -> Void) throws {
        var line: [UInt8] = []
        line.reserveCapacity(600)
        var lineNo = 1
        var lastWasCR = false
        func flush() throws {
            var lo = 0, hi = line.count
            while lo < hi, line[lo] == 0x20 || line[lo] == 0x09 { lo += 1 }
            while hi > lo, line[hi - 1] == 0x20 || line[hi - 1] == 0x09 { hi -= 1 }
            try body(lineNo, Array(line[lo..<hi]))
            line.removeAll(keepingCapacity: true)
            lineNo += 1
        }
        try reader.forEachChunk(cancel: cancel, progress: progress) { _, buf in
            for b in buf {
                if b == 0x0A {
                    if lastWasCR { lastWasCR = false; continue }
                    try flush()
                } else if b == 0x0D {
                    try flush()
                    lastWasCR = true
                } else {
                    lastWasCR = false
                    if line.count >= maxLineLength {
                        throw FormatError(line: lineNo, message: "Line is longer than \(maxLineLength) characters; this does not look like a record file.")
                    }
                    line.append(b)
                }
            }
        }
        if !line.isEmpty { try flush() }
    }

    /// Decodes ASCII hex pairs from `line[from...]`. `columnOffset` is the 1-based column of `line[from]`.
    static func decodeHex(_ line: [UInt8], from: Int, lineNo: Int) throws -> [UInt8] {
        let digits = line.count - from
        var out = [UInt8]()
        out.reserveCapacity(digits / 2)
        var i = from
        while i < line.count {
            guard let hi = nibble(line[i]) else { throw badChar(line, i, lineNo) }
            guard i + 1 < line.count else {
                throw FormatError(line: lineNo, message: "Odd number of hex digits; the record is truncated.")
            }
            guard let lo = nibble(line[i + 1]) else { throw badChar(line, i + 1, lineNo) }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }

    private static func badChar(_ line: [UInt8], _ i: Int, _ lineNo: Int) -> FormatError {
        let s = String(decoding: [line[i]], as: UTF8.self)
        let shown = line[i] >= 0x21 && line[i] < 0x7F ? "“\(s)”" : String(format: "0x%02X", line[i])
        return FormatError(line: lineNo, message: "Invalid hex digit \(shown) at column \(i + 1).")
    }

    @inline(__always) static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: return c - 0x30
        case 0x41...0x46: return c - 0x41 + 10
        case 0x61...0x66: return c - 0x61 + 10
        default: return nil
        }
    }

    static let hexDigits: [Character] = Array("0123456789ABCDEF")

    static func appendHex(_ value: UInt8, to s: inout String) {
        s.append(hexDigits[Int(value >> 4)])
        s.append(hexDigits[Int(value & 0xF)])
    }

    static func hex(_ value: UInt8) -> String {
        var s = ""
        appendHex(value, to: &s)
        return s
    }
}
