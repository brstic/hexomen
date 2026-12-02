import Foundation

/// Byte order applied by converters whose `usesByteOrder` is true.
public enum ByteOrder: Sendable, Equatable {
    case little, big
}

/// User-selectable Data Inspector settings.
public struct InspectorOptions: Sendable, Equatable {
    public var byteOrder: ByteOrder
    /// Show integer values as `0x…` (uppercase, zero-padded to the type width) instead of decimal.
    public var integersAsHex: Bool
    /// Code page used by the Char converter.
    public var codePage: SingleByteCodePage

    public init(byteOrder: ByteOrder = .little, integersAsHex: Bool = false, codePage: SingleByteCodePage = .windows1252) {
        self.byteOrder = byteOrder
        self.integersAsHex = integersAsHex
        self.codePage = codePage
    }
}

/// Outcome of decoding the bytes at the caret.
public enum DecodeResult: Equatable, Sendable {
    /// A displayable value and the number of bytes it occupies.
    case value(String, width: Int)
    /// The bytes do not form a valid value; the string explains why.
    case invalid(String)
    /// Fewer bytes are available than the type needs.
    case insufficientBytes(needed: Int)
}

/// A user-facing reason why text could not be converted to bytes.
public struct ConverterError: Error, Equatable, Sendable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public init(message: String) { self.message = message }
    public var description: String { message }
}

/// One row of the Data Inspector.
public protocol DataConverter: Sendable {
    /// Stable identifier, e.g. "int16", "uleb128", "guid". Used for persistence.
    var identifier: String { get }
    /// Name shown in the inspector, e.g. "Int16".
    var displayName: String { get }
    /// Maximum number of bytes this converter may consume.
    var maxBytes: Int { get }
    /// Whether the LE/BE switch affects this converter.
    var usesByteOrder: Bool { get }
    /// Decodes the bytes available from the caret (may be fewer than `maxBytes`).
    func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult
    var isEditable: Bool { get }
    /// Parses user text and returns the bytes to write starting at the caret. The result may
    /// have a different length than the currently decoded value (e.g. LEB128); the caller
    /// applies overwrite/fixed-size rules. `available` is the bytes currently at the caret.
    func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError>
}

public extension DataConverter {
    var isEditable: Bool { false }
    func encode(_ text: String, available: [UInt8], options: InspectorOptions) -> Result<[UInt8], ConverterError> {
        .failure(ConverterError("\(displayName) is read-only."))
    }
}

/// Versioned extension interface for third-party converters.
///
/// A plugin declares the interface version it was written against; `ConverterRegistry.load(plugin:)`
/// refuses versions it does not know, so a future incompatible change to `DataConverter`
/// can bump the version without old plugins misbehaving silently.
public protocol DataConverterPlugin {
    static var interfaceVersion: Int { get }
    static func makeConverters() -> [any DataConverter]
}

public enum PluginLoadError: Error, Equatable, CustomStringConvertible {
    case unsupportedInterfaceVersion(found: Int, supported: [Int])
    case duplicateIdentifier(String)

    public var description: String {
        switch self {
        case let .unsupportedInterfaceVersion(f, s):
            return "Plugin uses inspector interface version \(f); this version of Hexomen supports \(s.map(String.init).joined(separator: ", "))."
        case let .duplicateIdentifier(id):
            return "A converter with identifier “\(id)” is already registered."
        }
    }
}

/// The list of converters shown in the Data Inspector.
public enum ConverterRegistry {
    /// The plugin interface version implemented by this build.
    public static let currentInterfaceVersion = 1
    public static let supportedInterfaceVersions: [Int] = [1]

    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var registered: [any DataConverter] = []
    }
    private static let storage = Storage()

    /// Built-in converters in display order.
    public static var builtIns: [any DataConverter] { builtInList }

    private static let builtInList: [any DataConverter] = [
        BinaryConverter(),
        IntegerConverter(width: 1, signed: true),
        IntegerConverter(width: 1, signed: false),
        IntegerConverter(width: 2, signed: true),
        IntegerConverter(width: 2, signed: false),
        IntegerConverter(width: 3, signed: true),
        IntegerConverter(width: 3, signed: false),
        IntegerConverter(width: 4, signed: true),
        IntegerConverter(width: 4, signed: false),
        IntegerConverter(width: 8, signed: true),
        IntegerConverter(width: 8, signed: false),
        LEB128Converter(signed: true),
        LEB128Converter(signed: false),
        Float32Converter(),
        Float64Converter(),
        CharConverter(),
        UTF8Converter(),
        UTF16Converter(),
        DOSDateConverter(),
        DOSTimeConverter(),
        DOSDateTimeConverter(),
        UnixTimeConverter(width: 4),
        UnixTimeConverter(width: 8),
        FileTimeConverter(),
        OLEDateConverter(),
        GUIDConverter(),
    ]

    /// Adds a converter after the built-ins. A converter with the same identifier as an
    /// earlier registered one replaces it. Returns false (and does nothing) if the identifier
    /// collides with a built-in.
    @discardableResult
    public static func register(_ c: any DataConverter) -> Bool {
        if builtInList.contains(where: { $0.identifier == c.identifier }) { return false }
        storage.lock.lock(); defer { storage.lock.unlock() }
        if let i = storage.registered.firstIndex(where: { $0.identifier == c.identifier }) {
            storage.registered[i] = c
        } else {
            storage.registered.append(c)
        }
        return true
    }

    /// Built-ins followed by registered converters.
    public static var all: [any DataConverter] {
        storage.lock.lock(); defer { storage.lock.unlock() }
        return builtInList + storage.registered
    }

    /// Looks up a converter by identifier.
    public static func converter(withIdentifier id: String) -> (any DataConverter)? {
        all.first { $0.identifier == id }
    }

    /// Validates the plugin's interface version and registers its converters.
    /// Nothing is registered if any check fails.
    @discardableResult
    public static func load(plugin: any DataConverterPlugin.Type) throws -> [any DataConverter] {
        guard supportedInterfaceVersions.contains(plugin.interfaceVersion) else {
            throw PluginLoadError.unsupportedInterfaceVersion(found: plugin.interfaceVersion, supported: supportedInterfaceVersions)
        }
        let converters = plugin.makeConverters()
        var seen = Set<String>()
        for c in converters {
            if builtInList.contains(where: { $0.identifier == c.identifier }) || !seen.insert(c.identifier).inserted {
                throw PluginLoadError.duplicateIdentifier(c.identifier)
            }
        }
        for c in converters { register(c) }
        return converters
    }

    /// Removes all registered (non-built-in) converters. Intended for tests.
    static func removeAllRegistered() {
        storage.lock.lock(); storage.registered.removeAll(); storage.lock.unlock()
    }
}

// MARK: - Shared helpers

enum InspectorUtil {
    /// Assembles up to 8 bytes into an unsigned value in the given byte order.
    static func unsigned(_ bytes: ArraySlice<UInt8>, _ order: ByteOrder) -> UInt64 {
        var v: UInt64 = 0
        switch order {
        case .big: for b in bytes { v = v << 8 | UInt64(b) }
        case .little: for b in bytes.reversed() { v = v << 8 | UInt64(b) }
        }
        return v
    }

    /// Splits the low `width` bytes of `value` in the given byte order.
    static func bytes(of value: UInt64, width: Int, _ order: ByteOrder) -> [UInt8] {
        var le = [UInt8](repeating: 0, count: width)
        for i in 0..<width { le[i] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(i))) }
        return order == .little ? le : le.reversed()
    }

    static func hex(_ v: UInt64, digits: Int) -> String {
        let s = String(v, radix: 16, uppercase: true)
        return s.count >= digits ? s : String(repeating: "0", count: digits - s.count) + s
    }

    static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Parses integers typed into the inspector.
///
/// Accepted forms: decimal (`1234`, `-5`, `+7`), and `0x`-prefixed hex (`0x1F`, `-0x80`).
/// Un-prefixed text is always decimal, even in hex display mode. For signed types an
/// un-negated hex literal is a raw bit pattern of the type width, so `0xFF` for Int8 is −1
/// (matching how hex mode displays negative values).
enum IntegerTextParser {
    /// Returns the bit pattern (low `bits` bits significant) or an error.
    static func parse(_ text: String, bits: Int, signed: Bool) -> Result<UInt64, ConverterError> {
        var s = Substring(InspectorUtil.trimmed(text))
        guard !s.isEmpty else { return .failure(ConverterError("Enter a number.")) }
        var negative = false
        if s.first == "-" { negative = true; s = s.dropFirst() } else if s.first == "+" { s = s.dropFirst() }
        var radix = 10
        if s.lowercased().hasPrefix("0x") { radix = 16; s = s.dropFirst(2) }
        guard !s.isEmpty, s.allSatisfy({ radix == 16 ? $0.isHexDigit : ("0"..."9").contains($0) }),
              s.allSatisfy({ $0.isASCII }) else {
            return .failure(ConverterError("“\(text)” is not a valid \(radix == 16 ? "hexadecimal" : "decimal") number."))
        }
        guard let mag = UInt64(s, radix: radix) else { return .failure(outOfRange(bits: bits, signed: signed)) }
        let mask: UInt64 = bits >= 64 ? .max : (UInt64(1) << UInt64(bits)) - 1
        if signed {
            let maxNeg = UInt64(1) << UInt64(bits - 1)      // magnitude of the minimum value
            if negative {
                guard mag <= maxNeg else { return .failure(outOfRange(bits: bits, signed: signed)) }
                return .success((0 &- mag) & mask)
            }
            if radix == 16 {
                guard mag <= mask else { return .failure(outOfRange(bits: bits, signed: signed)) }
                return .success(mag)
            }
            guard mag < maxNeg else { return .failure(outOfRange(bits: bits, signed: signed)) }
            return .success(mag)
        } else {
            if negative && mag != 0 { return .failure(outOfRange(bits: bits, signed: signed)) }
            guard mag <= mask else { return .failure(outOfRange(bits: bits, signed: signed)) }
            return .success(mag)
        }
    }

    static func outOfRange(bits: Int, signed: Bool) -> ConverterError {
        if signed {
            let lo = bits >= 64 ? "\(Int64.min)" : "-\(UInt64(1) << UInt64(bits - 1))"
            let hi = bits >= 64 ? "\(Int64.max)" : "\((UInt64(1) << UInt64(bits - 1)) - 1)"
            return ConverterError("Value out of range (\(lo) to \(hi)).")
        }
        let hi = bits >= 64 ? "\(UInt64.max)" : "\((UInt64(1) << UInt64(bits)) - 1)"
        return ConverterError("Value out of range (0 to \(hi)).")
    }
}
