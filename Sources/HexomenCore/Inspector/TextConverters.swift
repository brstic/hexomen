import Foundation

/// The byte at the caret as a character of the current single-byte code page.
///
/// Unprintable or undefined bytes display as `\xHH`. Input: a single character
/// representable in the code page, or a `\xHH` escape.
public struct CharConverter: DataConverter {
    public init() {}
    public var identifier: String { "char" }
    public var displayName: String { "Char" }
    public var maxBytes: Int { 1 }
    public var usesByteOrder: Bool { false }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard let b = bytes.first else { return .insufficientBytes(needed: 1) }
        if let c = options.codePage.decode(b) { return .value(String(c), width: 1) }
        return .value("\\x" + InspectorUtil.hex(UInt64(b), digits: 2), width: 1)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        if text.count == 4, text.lowercased().hasPrefix("\\x"), let v = UInt8(text.dropFirst(2), radix: 16) {
            return .success([v])
        }
        guard text.count == 1, let c = text.first else {
            return .failure(ConverterError("Enter a single character (or \\xHH)."))
        }
        guard let b = options.codePage.encode(c) else {
            return .failure(ConverterError("“\(c)” cannot be represented in \(options.codePage.displayName)."))
        }
        return .success([b])
    }
}

/// Shared code-point text handling for the UTF converters.
///
/// Display: `U+XXXX c` (at least 4 hex digits), where the character is omitted for controls.
/// Input: a single Unicode scalar, or `U+XXXX` (anything after the hex digits, such as the
/// echoed character, is ignored when separated by whitespace).
enum CodePointText {
    static func display(_ s: Unicode.Scalar) -> String {
        let hex = "U+" + InspectorUtil.hex(UInt64(s.value), digits: 4)
        switch s.properties.generalCategory {
        case .control, .format, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator: return hex
        default: return hex + " " + String(Character(s))
        }
    }

    static func parse(_ text: String) -> Result<Unicode.Scalar, ConverterError> {
        let lower = text.lowercased()
        if lower.hasPrefix("u+") && text.count > 2 {
            let hexPart = text.dropFirst(2).prefix { !$0.isWhitespace }
            let rest = text.dropFirst(2 + hexPart.count)
            guard !hexPart.isEmpty, hexPart.count <= 8, hexPart.allSatisfy({ $0.isHexDigit && $0.isASCII }),
                  rest.isEmpty || rest.first!.isWhitespace,
                  let v = UInt32(hexPart, radix: 16) else {
                return .failure(ConverterError("“\(text)” is not a valid U+XXXX code point."))
            }
            guard let s = Unicode.Scalar(v) else {
                return .failure(ConverterError("U+\(hexPart.uppercased()) is not a valid Unicode scalar (surrogate or above U+10FFFF)."))
            }
            return .success(s)
        }
        let scalars = text.unicodeScalars
        guard scalars.count == 1, let s = scalars.first else {
            return .failure(ConverterError(scalars.isEmpty ? "Enter a character or U+XXXX." : "Enter exactly one code point (got \(scalars.count))."))
        }
        return .success(s)
    }
}

/// One UTF-8 encoded code point. Overlong forms, surrogates (U+D800–DFFF), values above
/// U+10FFFF, stray continuation bytes and truncated sequences are reported as invalid.
public struct UTF8Converter: DataConverter {
    public init() {}
    public var identifier: String { "utf8" }
    public var displayName: String { "UTF-8 code point" }
    public var maxBytes: Int { 4 }
    public var usesByteOrder: Bool { false }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard let lead = bytes.first else { return .insufficientBytes(needed: 1) }
        let length: Int
        var value: UInt32
        switch lead {
        case 0x00...0x7F: return .value(CodePointText.display(Unicode.Scalar(lead)), width: 1)
        case 0x80...0xBF: return .invalid("Unexpected continuation byte 0x\(InspectorUtil.hex(UInt64(lead), digits: 2))")
        case 0xC0, 0xC1: return .invalid("Overlong encoding (lead byte 0x\(InspectorUtil.hex(UInt64(lead), digits: 2)))")
        case 0xC2...0xDF: length = 2; value = UInt32(lead & 0x1F)
        case 0xE0...0xEF: length = 3; value = UInt32(lead & 0x0F)
        case 0xF0...0xF4: length = 4; value = UInt32(lead & 0x07)
        default: return .invalid("Invalid lead byte 0x\(InspectorUtil.hex(UInt64(lead), digits: 2))")
        }
        for i in 1..<length {
            guard i < bytes.count else {
                return .invalid("Truncated sequence: needs \(length) bytes, only \(bytes.count) available")
            }
            let b = bytes[i]
            guard b & 0xC0 == 0x80 else { return .invalid("Invalid continuation byte 0x\(InspectorUtil.hex(UInt64(b), digits: 2)) at +\(i)") }
            value = value << 6 | UInt32(b & 0x3F)
        }
        let minimum: UInt32 = length == 2 ? 0x80 : (length == 3 ? 0x800 : 0x10000)
        if value < minimum { return .invalid("Overlong encoding of U+\(InspectorUtil.hex(UInt64(value), digits: 4))") }
        if (0xD800...0xDFFF).contains(value) { return .invalid("Encoded surrogate U+\(InspectorUtil.hex(UInt64(value), digits: 4)) is not allowed in UTF-8") }
        guard value <= 0x10FFFF, let s = Unicode.Scalar(value) else { return .invalid("Code point above U+10FFFF") }
        return .value(CodePointText.display(s), width: length)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        CodePointText.parse(text).map { Array(String(Character($0)).utf8) }
    }
}

/// One UTF-16 code unit; if it is a high surrogate followed by a low surrogate, the pair.
/// Unpaired surrogates are reported as invalid.
public struct UTF16Converter: DataConverter {
    public init() {}
    public var identifier: String { "utf16" }
    public var displayName: String { "UTF-16 code unit" }
    public var maxBytes: Int { 4 }
    public var usesByteOrder: Bool { true }
    public var isEditable: Bool { true }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= 2 else { return .insufficientBytes(needed: 2) }
        let u = UInt16(InspectorUtil.unsigned(bytes[0..<2], options.byteOrder))
        let uHex = InspectorUtil.hex(UInt64(u), digits: 4)
        switch u {
        case 0xD800...0xDBFF:
            guard bytes.count >= 4 else { return .invalid("High surrogate 0x\(uHex) without a following low surrogate (truncated)") }
            let l = UInt16(InspectorUtil.unsigned(bytes[2..<4], options.byteOrder))
            guard (0xDC00...0xDFFF).contains(l) else { return .invalid("Unpaired high surrogate 0x\(uHex)") }
            let v = 0x10000 + (UInt32(u - 0xD800) << 10 | UInt32(l - 0xDC00))
            let s = Unicode.Scalar(v)!
            return .value(CodePointText.display(s) + " (\(uHex) \(InspectorUtil.hex(UInt64(l), digits: 4)))", width: 4)
        case 0xDC00...0xDFFF:
            return .invalid("Unpaired low surrogate 0x\(uHex)")
        default:
            return .value(CodePointText.display(Unicode.Scalar(u)!), width: 2)
        }
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        CodePointText.parse(text).map { s in
            String(Character(s)).utf16.flatMap { InspectorUtil.bytes(of: UInt64($0), width: 2, options.byteOrder) }
        }
    }
}
