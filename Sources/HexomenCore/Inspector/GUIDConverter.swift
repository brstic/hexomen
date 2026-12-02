import Foundation

/// A Windows GUID in its in-memory (mixed-endian) layout: Data1 UInt32 LE, Data2 UInt16 LE,
/// Data3 UInt16 LE, Data4 8 bytes as stored. Displayed as `{XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}`.
/// The LE/BE switch is deliberately ignored: the layout is fixed by the Windows ABI.
/// Input: 32 hex digits with optional braces and hyphens in the canonical positions.
public struct GUIDConverter: DataConverter {
    public init() {}
    public var identifier: String { "guid" }
    public var displayName: String { "GUID" }
    public var maxBytes: Int { 16 }
    public var usesByteOrder: Bool { false }
    public var isEditable: Bool { true }

    /// Byte order of the stored bytes in display (canonical text) order.
    private static let displayOrder = [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15]

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard bytes.count >= 16 else { return .insufficientBytes(needed: 16) }
        let hex = Self.displayOrder.map { InspectorUtil.hex(UInt64(bytes[$0]), digits: 2) }
        let groups = [hex[0..<4], hex[4..<6], hex[6..<8], hex[8..<10], hex[10..<16]].map { $0.joined() }
        return .value("{" + groups.joined(separator: "-") + "}", width: 16)
    }

    public func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        var s = Substring(InspectorUtil.trimmed(text))
        if s.hasPrefix("{") && s.hasSuffix("}") { s = s.dropFirst().dropLast() }
        let fail = ConverterError("Expected a GUID like {00112233-4455-6677-8899-AABBCCDDEEFF}.")
        if s.contains("-") {
            let parts = s.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.map(\.count) == [8, 4, 4, 4, 12] else { return .failure(fail) }
            s = Substring(parts.joined())
        }
        guard s.count == 32, s.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return .failure(fail) }
        var display = [UInt8]()
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            display.append(UInt8(s[i..<j], radix: 16)!)
            i = j
        }
        var out = [UInt8](repeating: 0, count: 16)
        for (k, src) in Self.displayOrder.enumerated() { out[src] = display[k] }
        return .success(out)
    }
}
