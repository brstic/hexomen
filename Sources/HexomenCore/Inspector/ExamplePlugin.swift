import Foundation

/// Example of the versioned plugin interface: a read-only converter that reports the
/// population count and parity of the byte at the caret.
///
/// Load with `try ConverterRegistry.load(plugin: ExampleBitCountPlugin.self)`.
public enum ExampleBitCountPlugin: DataConverterPlugin {
    public static var interfaceVersion: Int { 1 }
    public static func makeConverters() -> [any DataConverter] { [BitCountConverter()] }
}

/// "3 bits set, odd parity" for the first byte. Read-only (uses the protocol's default
/// `isEditable`/`encode`).
public struct BitCountConverter: DataConverter {
    public init() {}
    public var identifier: String { "example.bitcount" }
    public var displayName: String { "Bit count / parity" }
    public var maxBytes: Int { 1 }
    public var usesByteOrder: Bool { false }

    public func decode(_ bytes: [UInt8], options: InspectorOptions) -> DecodeResult {
        guard let b = bytes.first else { return .insufficientBytes(needed: 1) }
        let n = b.nonzeroBitCount
        return .value("\(n) bit\(n == 1 ? "" : "s") set, \(n % 2 == 0 ? "even" : "odd") parity", width: 1)
    }
}
