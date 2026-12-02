import Foundation

/// Text forms shared by the IEEE 754 converters.
///
/// Display: shortest round-tripping decimal (Swift's `description`), `+Inf` / `-Inf`, `-0`,
/// and NaNs with their full bit pattern: `NaN (0x7FC00000)` for quiet NaNs,
/// `sNaN (0x7F800001)` for signalling NaNs.
///
/// Input: any decimal or hex-float literal, `nan` (canonical quiet NaN), `-nan`,
/// `inf`/`infinity` with optional sign, `-0`, and the display NaN forms (`NaN (0x…)`,
/// `sNaN (0x…)`, `nan(0x…)`) which restore the exact payload. Finite literals that overflow
/// to infinity are rejected.
enum FloatText {
    enum Special { case nan(negative: Bool), infinity(negative: Bool), bits(UInt64) }

    static func special(_ text: String) -> Result<Special, ConverterError>? {
        let t = InspectorUtil.trimmed(text).lowercased()
        switch t {
        case "nan", "+nan": return .success(.nan(negative: false))
        case "-nan": return .success(.nan(negative: true))
        case "inf", "+inf", "infinity", "+infinity", "∞", "+∞": return .success(.infinity(negative: false))
        case "-inf", "-infinity", "-∞": return .success(.infinity(negative: true))
        default: break
        }
        // "nan (0x7fc00000)", "snan (0x...)", "nan(0x...)"
        for prefix in ["snan", "nan"] where t.hasPrefix(prefix) {
            var rest = t.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            guard rest.hasPrefix("("), rest.hasSuffix(")") else { return .failure(ConverterError("Invalid NaN syntax. Use e.g. “NaN (0x7FC00000)”.")) }
            rest = String(rest.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            guard rest.hasPrefix("0x"), let v = UInt64(rest.dropFirst(2), radix: 16) else {
                return .failure(ConverterError("Invalid NaN payload “\(rest)”."))
            }
            return .success(.bits(v))
        }
        return nil
    }

    static func describe<F: BinaryFloatingPoint & CustomStringConvertible>(_ f: F, bits: UInt64, hexDigits: Int) -> String {
        if f.isNaN { return (f.isSignalingNaN ? "sNaN" : "NaN") + " (0x" + InspectorUtil.hex(bits, digits: hexDigits) + ")" }
        if f.isInfinite { return f < 0 ? "-Inf" : "+Inf" }
        if f == 0 { return f.sign == .minus ? "-0" : "0" }
        // Float32 is shown like HxD: the value widened to double with 15 significant digits
        // (e.g. 6.72623262875912e-44, 0.100000001490116); Float64 keeps the shortest round-trip form.
        if F.self == Float.self { return String(format: "%.15g", Double(f)) }
        return f.description
    }
}

/// IEEE 754 binary32.
public struct Float32Converter: DataConverter {
    public init() {}
    public var identifier: String { "float32" }
    public var displayName: String { "Float32" }
    public var maxBytes: Int { 4 }
    public var usesByteOrder: Bool { true }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= 4 else { return .insufficientBytes(needed: 4) }
        let bits = UInt32(InspectorUtil.unsigned(bytes[0..<4], options.byteOrder))
        return .value(FloatText.describe(Float(bitPattern: bits), bits: UInt64(bits), hexDigits: 8), width: 4)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        let bits: UInt32
        switch FloatText.special(text) {
        case .failure(let e)?: return .failure(e)
        case .success(.nan(let neg))?: bits = neg ? 0xFFC0_0000 : 0x7FC0_0000
        case .success(.infinity(let neg))?: bits = (neg ? -Float.infinity : Float.infinity).bitPattern
        case .success(.bits(let b))?:
            guard b <= UInt32.max, Float(bitPattern: UInt32(b)).isNaN else { return .failure(ConverterError("0x\(String(b, radix: 16, uppercase: true)) is not a Float32 NaN bit pattern.")) }
            bits = UInt32(b)
        case nil:
            let t = InspectorUtil.trimmed(text)
            guard !t.isEmpty, let f = Float(t), !f.isNaN else { return .failure(ConverterError("“\(text)” is not a valid number.")) }
            guard f.isFinite else { return .failure(ConverterError("Value out of range for Float32 (max ±3.4028235e+38).")) }
            bits = f.bitPattern
        }
        return .success(InspectorUtil.bytes(of: UInt64(bits), width: 4, options.byteOrder))
    }
}

/// IEEE 754 binary64.
public struct Float64Converter: DataConverter {
    public init() {}
    public var identifier: String { "float64" }
    public var displayName: String { "Float64" }
    public var maxBytes: Int { 8 }
    public var usesByteOrder: Bool { true }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= 8 else { return .insufficientBytes(needed: 8) }
        let bits = InspectorUtil.unsigned(bytes[0..<8], options.byteOrder)
        return .value(FloatText.describe(Double(bitPattern: bits), bits: bits, hexDigits: 16), width: 8)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        let bits: UInt64
        switch FloatText.special(text) {
        case .failure(let e)?: return .failure(e)
        case .success(.nan(let neg))?: bits = neg ? 0xFFF8_0000_0000_0000 : 0x7FF8_0000_0000_0000
        case .success(.infinity(let neg))?: bits = (neg ? -Double.infinity : Double.infinity).bitPattern
        case .success(.bits(let b))?:
            guard Double(bitPattern: b).isNaN else { return .failure(ConverterError("0x\(String(b, radix: 16, uppercase: true)) is not a Float64 NaN bit pattern.")) }
            bits = b
        case nil:
            let t = InspectorUtil.trimmed(text)
            guard !t.isEmpty, let d = Double(t), !d.isNaN else { return .failure(ConverterError("“\(text)” is not a valid number.")) }
            guard d.isFinite else { return .failure(ConverterError("Value out of range for Float64.")) }
            bits = d.bitPattern
        }
        return .success(InspectorUtil.bytes(of: bits, width: 8, options.byteOrder))
    }
}
