import Foundation

/// Size units for byte counts and offsets (binary: 1 KB = 1024 bytes, as hex editors and flash tools use).
public enum SizeUnit: Int, CaseIterable, Sendable {
    case bytes = 0, kb, mb, gb
    public var multiplier: Int64 { [1, 1 << 10, 1 << 20, 1 << 30][rawValue] }
    public var title: String { ["bytes", "KB", "MB", "GB"][rawValue] }
}

public enum SizeParseError: Error, Equatable, CustomStringConvertible {
    case empty, invalid(String), notWholeBytes(String), tooLarge
    public var description: String {
        switch self {
        case .empty: return "Enter a size."
        case let .invalid(s): return "“\(s)” is not a valid size. Examples: 512, 512 KB, 512k, 1.5 MB, 0x80000."
        case let .notWholeBytes(s): return "“\(s)” is not a whole number of bytes."
        case .tooLarge: return "The size is too large."
        }
    }
}

/// Parses sizes and offsets typed by people.
///
/// * A unit suffix wins over `defaultUnit`: `k`/`kb`/`kib`, `m`/`mb`/`mib`, `g`/`gb`/`gib`, `bytes`.
///   With a suffix (or a non-byte default unit) the number is decimal and may have a fraction
///   (`1.5 MB`), as long as the result is a whole number of bytes.
/// * Without a suffix and with `defaultUnit == .bytes`, the number uses `radix` (hex/decimal/octal);
///   `0x…`, `$…`, `…h`, `0o…` and `0d…` prefixes/suffixes work as everywhere else.
public enum SizeParser {
    public static func parse(_ text: String, defaultUnit: SizeUnit = .bytes, radix: NumberParser.Radix = .decimal) -> Result<Int64, SizeParseError> {
        var s = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "_", with: "")
        guard !s.isEmpty else { return .failure(.empty) }
        let lower = s.lowercased()
        // Explicit radix prefixes always mean a plain byte count in that radix.
        if lower.hasPrefix("0x") || lower.hasPrefix("$") || lower.hasPrefix("0o") || lower.hasPrefix("0d") {
            guard let v = NumberParser.parseOffset(s, defaultRadix: radix) else { return .failure(.invalid(text)) }
            return scale(Decimal(v), defaultUnit, text)
        }
        // Unit suffix.
        let suffixes: [(String, SizeUnit)] = [("gib", .gb), ("gb", .gb), ("g", .gb), ("mib", .mb), ("mb", .mb), ("m", .mb),
                                              ("kib", .kb), ("kb", .kb), ("k", .kb), ("bytes", .bytes), ("byte", .bytes)]
        var unit: SizeUnit? = nil
        for (suf, u) in suffixes where lower.hasSuffix(suf) {
            // A trailing "b"-less suffix like "k" must follow a digit or space ("12k"), not be a hex digit run.
            let body = String(s.dropLast(suf.count)).trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty, body.last!.isNumber || body.last == "." else { continue }
            unit = u; s = body
            break
        }
        if let u = unit { return decimalScaled(s, u, text) }
        if defaultUnit != .bytes { return decimalScaled(s, defaultUnit, text) }
        guard let v = NumberParser.parseOffset(s, defaultRadix: radix) else { return .failure(.invalid(text)) }
        return .success(v)
    }

    private static func decimalScaled(_ s: String, _ u: SizeUnit, _ original: String) -> Result<Int64, SizeParseError> {
        guard s.allSatisfy({ $0.isNumber || $0 == "." }), s.filter({ $0 == "." }).count <= 1, let d = Decimal(string: s) else { return .failure(.invalid(original)) }
        return scale(d, u, original)
    }

    private static func scale(_ d: Decimal, _ u: SizeUnit, _ original: String) -> Result<Int64, SizeParseError> {
        let bytes = d * Decimal(u.multiplier)
        guard bytes <= Decimal(Int64.max) else { return .failure(.tooLarge) }
        var rounded = Decimal(), copy = bytes
        NSDecimalRound(&rounded, &copy, 0, .plain)
        guard rounded == bytes else { return .failure(.notWholeBytes(original)) }
        return .success(NSDecimalNumber(decimal: rounded).int64Value)
    }

    /// "512 KB", "1.5 MB", "300 bytes" (binary units, at most one decimal).
    public static func human(_ n: Int64) -> String {
        let a = abs(n)
        for u in [SizeUnit.gb, .mb, .kb] where a >= u.multiplier {
            let v = Double(n) / Double(u.multiplier)
            let s = v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v)
            return "\(s) \(u.title)"
        }
        return "\(n) byte\(a == 1 ? "" : "s")"
    }

    /// "512 KB (524,288 bytes)", or just "300 bytes" for small values.
    public static func describe(_ n: Int64) -> String {
        let grouped = NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal)
        return abs(n) < 1024 ? "\(grouped) byte\(abs(n) == 1 ? "" : "s")" : "\(human(n)) (\(grouped) bytes)"
    }
}
