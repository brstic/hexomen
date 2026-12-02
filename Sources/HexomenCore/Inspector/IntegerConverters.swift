import Foundation

/// The 8 bits of the byte at the caret, most significant bit first. Editable: exactly eight
/// `0`/`1` digits (spaces and underscores between them are ignored).
public struct BinaryConverter: DataConverter {
    public init() {}
    public var identifier: String { "binary" }
    public var displayName: String { "Binary" }
    public var maxBytes: Int { 1 }
    public var usesByteOrder: Bool { false }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard let b = bytes.first else { return .insufficientBytes(needed: 1) }
        let s = String(b, radix: 2)
        return .value(String(repeating: "0", count: 8 - s.count) + s, width: 1)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        let digits = text.filter { $0 != " " && $0 != "_" }
        guard digits.count == 8, digits.allSatisfy({ $0 == "0" || $0 == "1" }), let v = UInt8(digits, radix: 2) else {
            return .failure(ConverterError("Enter exactly 8 binary digits (0 or 1)."))
        }
        return .success([v])
    }
}

/// Fixed-width two's-complement / unsigned integers of 1, 2, 3, 4 or 8 bytes.
///
/// Display: decimal, or in hex mode `0x` followed by uppercase digits zero-padded to the
/// type width (negative signed values show their two's-complement bit pattern, e.g. Int8 −1
/// is `0xFF`). Input: see `IntegerTextParser`.
public struct IntegerConverter: DataConverter {
    public let width: Int
    public let signed: Bool

    public init(width: Int, signed: Bool) {
        precondition([1, 2, 3, 4, 8].contains(width), "unsupported integer width")
        self.width = width
        self.signed = signed
    }

    public var identifier: String { (signed ? "int" : "uint") + "\(width * 8)" }
    public var displayName: String { (signed ? "Int" : "UInt") + "\(width * 8)" }
    public var maxBytes: Int { width }
    public var usesByteOrder: Bool { width > 1 }
    public var isEditable: Bool { true }

    private var bits: Int { width * 8 }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= width else { return .insufficientBytes(needed: width) }
        let raw = InspectorUtil.unsigned(bytes[0..<width], options.byteOrder)
        if options.integersAsHex {
            return .value("0x" + InspectorUtil.hex(raw, digits: width * 2), width: width)
        }
        if signed {
            // Sign-extend from `bits` to 64 bits.
            let shift = UInt64(64 - bits)
            let v = Int64(bitPattern: raw << shift) >> Int64(shift)
            return .value(String(v), width: width)
        }
        return .value(String(raw), width: width)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        IntegerTextParser.parse(text, bits: bits, signed: signed).map {
            InspectorUtil.bytes(of: $0, width: width, options.byteOrder)
        }
    }
}

/// LEB128 variable-length integers (DWARF, WebAssembly, Android DEX), up to 64 bits.
///
/// Decoding reads at most 10 bytes. A value whose continuation bit is still set on the last
/// available byte is "incomplete"; anything that does not fit in 64 bits is an overflow.
/// Non-minimal encodings decode normally. Encoding always produces the minimal form, which
/// may be shorter or longer than the bytes currently at the caret.
public struct LEB128Converter: DataConverter {
    public let signed: Bool
    public static let maxLength = 10

    public init(signed: Bool) { self.signed = signed }

    public var identifier: String { signed ? "sleb128" : "uleb128" }
    public var displayName: String { signed ? "SLEB128" : "ULEB128" }
    public var maxBytes: Int { Self.maxLength }
    public var usesByteOrder: Bool { false }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard !bytes.isEmpty else { return .insufficientBytes(needed: 1) }
        var result: UInt64 = 0
        let limit = min(bytes.count, Self.maxLength)
        for i in 0..<limit {
            let b = bytes[i]
            let payload = UInt64(b & 0x7F)
            let last = b & 0x80 == 0
            if i == 9 {
                // Only 1 payload bit is left (bit 63), and this must be the final byte.
                guard last else { return .invalid("Overflow: longer than 10 bytes") }
                if signed {
                    guard payload == 0x00 || payload == 0x7F else { return .invalid("Overflow: exceeds 64 bits") }
                } else {
                    guard payload <= 1 else { return .invalid("Overflow: exceeds 64 bits") }
                }
            }
            result |= payload << UInt64(7 * i)
            if last {
                let width = i + 1
                if signed {
                    let used = 7 * width
                    if used < 64 && b & 0x40 != 0 { result |= ~UInt64(0) << UInt64(used) }
                    return .value(format(signed: Int64(bitPattern: result), options), width: width)
                }
                return .value(format(unsigned: result, options), width: width)
            }
        }
        return .invalid("Incomplete: continuation bit set on last available byte")
    }

    private func format(unsigned v: UInt64, _ o: InspectorOptions) -> String {
        o.integersAsHex ? "0x" + String(v, radix: 16, uppercase: true) : String(v)
    }

    private func format(signed v: Int64, _ o: InspectorOptions) -> String {
        guard o.integersAsHex else { return String(v) }
        return v < 0 ? "-0x" + String(v.magnitude, radix: 16, uppercase: true) : "0x" + String(v, radix: 16, uppercase: true)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        IntegerTextParser.parse(text, bits: 64, signed: signed).map { signed ? Self.encodeSigned(Int64(bitPattern: $0)) : Self.encodeUnsigned($0) }
    }

    public static func encodeUnsigned(_ value: UInt64) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        repeat {
            var b = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { b |= 0x80 }
            out.append(b)
        } while v != 0
        return out
    }

    public static func encodeSigned(_ value: Int64) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        while true {
            let b = UInt8(truncatingIfNeeded: v) & 0x7F
            v >>= 7
            let done = (v == 0 && b & 0x40 == 0) || (v == -1 && b & 0x40 != 0)
            out.append(done ? b : b | 0x80)
            if done { return out }
        }
    }
}
