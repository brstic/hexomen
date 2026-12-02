import Foundation

/// Errors shared by the text exporters.
public enum ExportError: Error, Equatable, CustomStringConvertible {
    /// The output would exceed `ExportLimits.maxBytesForPasteboard`.
    case tooLargeForPasteboard(predictedSize: Int64)
    case invalidRange(Range<Int64>, count: Int64)
    case invalidOption(String)
    case streamWriteFailed(String)

    public var description: String {
        switch self {
        case let .tooLargeForPasteboard(n):
            return "The text would be about \(ByteCountFormatter.string(fromByteCount: n, countStyle: .file)), too large for the clipboard (limit \(ByteCountFormatter.string(fromByteCount: ExportLimits.maxBytesForPasteboard, countStyle: .file))). Export to a file instead."
        case let .invalidRange(r, c):
            return "Range \(r.lowerBound)..<\(r.upperBound) is outside the data (length \(c))."
        case let .invalidOption(m):
            return m
        case let .streamWriteFailed(m):
            return "Writing the export failed: \(m)"
        }
    }
}

public enum ExportLimits {
    /// Maximum UTF-8 size of text the UI may put on the pasteboard.
    public static let maxBytesForPasteboard: Int64 = 16 << 20

    /// Throws `ExportError.tooLargeForPasteboard` when `predictedSize` exceeds the limit.
    public static func checkPasteboard(predictedSize: Int64) throws {
        if predictedSize > maxBytesForPasteboard { throw ExportError.tooLargeForPasteboard(predictedSize: predictedSize) }
    }
}

/// Sinks for the streaming exporters.
public enum ExportSink {
    /// A sink writing UTF-8 to an (opened) `OutputStream`.
    public static func outputStream(_ stream: OutputStream) -> (String) throws -> Void {
        return { text in
            var bytes = Array(text.utf8)
            var offset = 0
            while offset < bytes.count {
                let n = bytes.withUnsafeMutableBufferPointer { buf in
                    stream.write(buf.baseAddress! + offset, maxLength: buf.count - offset)
                }
                if n <= 0 {
                    throw ExportError.streamWriteFailed(stream.streamError?.localizedDescription ?? "stream closed")
                }
                offset += n
            }
            bytes.removeAll()
        }
    }
}

/// Batches small appends into larger sink calls and optionally enforces a size cap.
final class TextBatcher {
    private var buffer = ""
    private let sink: (String) throws -> Void
    private let threshold: Int
    private let cap: Int64?
    private let capReport: Int64
    private(set) var written: Int64 = 0

    init(threshold: Int = 64 << 10, cap: Int64? = nil, capReport: Int64 = 0, sink: @escaping (String) throws -> Void) {
        self.sink = sink
        self.threshold = threshold
        self.cap = cap
        self.capReport = capReport
        buffer.reserveCapacity(threshold + 1024)
    }

    func append(_ s: String) throws {
        buffer += s
        if buffer.utf8.count >= threshold { try flush() }
    }

    func flush() throws {
        if buffer.isEmpty { return }
        written += Int64(buffer.utf8.count)
        if let cap, written > cap { throw ExportError.tooLargeForPasteboard(predictedSize: max(capReport, written)) }
        try sink(buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}

/// Validates `range` against `reader`, defaulting to the whole reader.
func resolveRange(_ range: Range<Int64>?, _ reader: any ByteReader) throws -> Range<Int64> {
    let r = range ?? 0..<reader.count
    guard r.lowerBound >= 0, r.upperBound <= reader.count else {
        throw ExportError.invalidRange(r, count: reader.count)
    }
    return r
}

/// Small "Copy as …" helpers.
public enum CopyFormats {
    private static let upper = Array("0123456789ABCDEF")
    private static let lower = Array("0123456789abcdef")

    /// `[0xDE, 0xAD]` → `"DE AD"` (with the given separator).
    public static func hexString(bytes: [UInt8], separator: String = " ", uppercase: Bool = true) -> String {
        let digits = uppercase ? upper : lower
        var s = ""
        s.reserveCapacity(bytes.count * (2 + separator.utf8.count))
        for (i, b) in bytes.enumerated() {
            if i > 0 { s += separator }
            s.append(digits[Int(b >> 4)])
            s.append(digits[Int(b & 0xF)])
        }
        return s
    }

    /// Formats an offset. Hex uses an optional `0x` prefix, octal `0o`; decimal has none.
    public static func offset(_ value: Int64,
                              radix: NumberParser.Radix = .hex,
                              uppercase: Bool = true,
                              minimumDigits: Int = 0,
                              prefix: Bool = false) -> String {
        var digits = String(value.magnitude, radix: radix.rawValue, uppercase: uppercase)
        if digits.count < minimumDigits { digits = String(repeating: "0", count: minimumDigits - digits.count) + digits }
        var p = ""
        if prefix {
            switch radix {
            case .hex: p = "0x"
            case .octal: p = "0o"
            case .decimal: p = ""
            }
        }
        return (value < 0 ? "-" : "") + p + digits
    }
}
