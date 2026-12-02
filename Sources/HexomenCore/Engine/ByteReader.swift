import Foundation

/// Errors raised by byte sources and readers.
public enum ByteSourceError: Error, Equatable, CustomStringConvertible {
    case outOfBounds(offset: Int64, length: Int64)
    case shortRead(offset: Int64, expected: Int, got: Int)
    case io(errno: Int32, path: String)
    case cancelled

    public var description: String {
        switch self {
        case let .outOfBounds(o, l): return "Offset \(o) is outside the data (length \(l))."
        case let .shortRead(o, e, g): return "Expected \(e) bytes at offset \(o) but only \(g) could be read. The file may have been truncated externally."
        case let .io(e, p): return "I/O error \(e) (\(String(cString: strerror(e)))) on \(p)."
        case .cancelled: return "The operation was cancelled."
        }
    }
}

/// A random-access, immutable view of bytes. Every analysis, search, export and compare
/// job reads through this protocol so it can run on a stable revision (a `PieceTable` snapshot)
/// or on plain test data.
public protocol ByteReader: Sendable {
    /// Total number of bytes.
    var count: Int64 { get }
    /// Copies exactly `range.count` bytes into `buffer` (which must be at least that large).
    func read(_ range: Range<Int64>, into buffer: UnsafeMutableRawBufferPointer) throws
}

public extension ByteReader {
    /// Reads `range` and returns its bytes. Intended for bounded ranges only.
    func bytes(_ range: Range<Int64>) throws -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= count else {
            throw ByteSourceError.outOfBounds(offset: range.upperBound, length: count)
        }
        let n = Int(range.count)
        if n == 0 { return [] }
        var out = [UInt8](repeating: 0, count: n)
        try out.withUnsafeMutableBytes { try read(range, into: $0) }
        return out
    }

    /// Reads all bytes. Only for small data (tests, fixtures).
    func allBytes() throws -> [UInt8] { try bytes(0..<count) }

    /// Iterates `range` in chunks of at most `chunkSize` bytes. The closure receives the
    /// absolute offset of the chunk and a buffer that is only valid during the call.
    func forEachChunk(in range: Range<Int64>? = nil,
                      chunkSize: Int = 1 << 20,
                      cancel: CancellationToken? = nil,
                      progress: ((Int64, Int64) -> Void)? = nil,
                      _ body: (Int64, UnsafeRawBufferPointer) throws -> Void) throws {
        let r = range ?? 0..<count
        guard r.lowerBound >= 0, r.upperBound <= count else {
            throw ByteSourceError.outOfBounds(offset: r.upperBound, length: count)
        }
        let size = max(1, chunkSize)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var pos = r.lowerBound
        while pos < r.upperBound {
            if cancel?.isCancelled == true { throw ByteSourceError.cancelled }
            let n = Int(min(Int64(size), r.upperBound - pos))
            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<n])
            try read(pos..<(pos + Int64(n)), into: slice)
            try body(pos, UnsafeRawBufferPointer(slice))
            pos += Int64(n)
            progress?(pos - r.lowerBound, r.length)
        }
    }
}

/// An in-memory reader, used by tests, fixtures and small generated content.
public struct MemoryReader: ByteReader {
    public let storage: [UInt8]
    public init(_ bytes: [UInt8]) { storage = bytes }
    public init(_ data: Data) { storage = [UInt8](data) }
    public var count: Int64 { Int64(storage.count) }
    public func read(_ range: Range<Int64>, into buffer: UnsafeMutableRawBufferPointer) throws {
        guard range.lowerBound >= 0, range.upperBound <= count, buffer.count >= range.count else {
            throw ByteSourceError.outOfBounds(offset: range.upperBound, length: count)
        }
        if range.isEmpty { return }
        storage.withUnsafeBytes { src in
            buffer.baseAddress!.copyMemory(from: src.baseAddress! + Int(range.lowerBound), byteCount: Int(range.count))
        }
    }
}

/// A reader exposing a sub-range of another reader as a zero-based reader.
public struct SliceReader: ByteReader {
    public let base: any ByteReader
    public let range: Range<Int64>
    public init(_ base: any ByteReader, _ range: Range<Int64>) { self.base = base; self.range = range }
    public var count: Int64 { range.length }
    public func read(_ r: Range<Int64>, into buffer: UnsafeMutableRawBufferPointer) throws {
        guard r.lowerBound >= 0, r.upperBound <= count else { throw ByteSourceError.outOfBounds(offset: r.upperBound, length: count) }
        try base.read((range.lowerBound + r.lowerBound)..<(range.lowerBound + r.upperBound), into: buffer)
    }
}

/// Cooperative cancellation flag shared between a job and its UI.
public final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public func check() throws { if isCancelled { throw ByteSourceError.cancelled } }
}

/// Parses offsets typed by users. Accepts `0x`/`$`/`h` suffix hex, `0o` octal, plain decimal,
/// and an explicit default radix for un-prefixed input.
public enum NumberParser {
    public enum Radix: Int, CaseIterable, Sendable { case hex = 16, decimal = 10, octal = 8 }

    public static func parseUnsigned(_ text: String, defaultRadix: Radix = .hex) -> UInt64? {
        var s = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "")
        var radix = defaultRadix.rawValue
        let lower = s.lowercased()
        if lower.hasPrefix("0x") { radix = 16; s = String(s.dropFirst(2)) }
        else if lower.hasPrefix("$") { radix = 16; s = String(s.dropFirst(1)) }
        else if lower.hasPrefix("0o") { radix = 8; s = String(s.dropFirst(2)) }
        else if lower.hasPrefix("0d") { radix = 10; s = String(s.dropFirst(2)) }
        else if lower.hasSuffix("h"), s.count > 1 { radix = 16; s = String(s.dropLast()) }
        guard !s.isEmpty else { return nil }
        return UInt64(s, radix: radix)
    }

    /// Parses an Int64 that must fit in a non-negative signed 64-bit offset.
    public static func parseOffset(_ text: String, defaultRadix: Radix = .hex) -> Int64? {
        guard let v = parseUnsigned(text, defaultRadix: defaultRadix), v <= UInt64(Int64.max) else { return nil }
        return Int64(v)
    }

    /// Parses a hex byte string: whitespace allowed between bytes, every byte must be two digits.
    public static func parseHexBytes(_ text: String) -> Result<[UInt8], HexParseError> {
        var out: [UInt8] = []
        var pending: UInt8? = nil
        var index = 0
        for ch in text {
            defer { index += 1 }
            if ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "," {
                if pending != nil { return .failure(.oddDigits(position: index)) }
                continue
            }
            guard let v = ch.hexDigitValue else { return .failure(.invalidCharacter(ch, position: index)) }
            if let p = pending { out.append(p << 4 | UInt8(v)); pending = nil } else { pending = UInt8(v) }
        }
        if pending != nil { return .failure(.oddDigits(position: index)) }
        return .success(out)
    }
}

public enum HexParseError: Error, Equatable, CustomStringConvertible {
    case invalidCharacter(Character, position: Int)
    case oddDigits(position: Int)
    public var description: String {
        switch self {
        case let .invalidCharacter(c, p): return "Invalid character “\(c)” at position \(p + 1). Only hex digits and whitespace are allowed."
        case let .oddDigits(p): return "Odd number of hex digits near position \(p). Every byte needs two digits."
        }
    }
}

public extension Range where Bound == Int64 {
    /// The number of bytes in the range as a 64-bit value (`count` is `Int`).
    @inline(__always) var length: Int64 { upperBound - lowerBound }
}
