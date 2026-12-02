import Foundation

/// Parameters of a CRC in the Rocksoft / reveng model.
///
/// `poly`, `initial` and `xorOut` are given in normal (non-reflected) form, exactly as listed
/// in the reveng "Catalogue of parametrised CRC algorithms". Values wider than `width` are masked.
public struct CRCParameters: Hashable, Sendable {
    public var name: String
    /// Register width in bits, 1...64.
    public var width: Int
    public var poly: UInt64
    public var initial: UInt64
    public var reflectIn: Bool
    public var reflectOut: Bool
    public var xorOut: UInt64
    /// CRC of the ASCII string "123456789", when known.
    public var check: UInt64?

    public init(name: String, width: Int, poly: UInt64, initial: UInt64, reflectIn: Bool,
                reflectOut: Bool, xorOut: UInt64, check: UInt64? = nil) {
        precondition((1...64).contains(width), "CRC width must be 1...64")
        self.name = name
        self.width = width
        self.poly = poly
        self.initial = initial
        self.reflectIn = reflectIn
        self.reflectOut = reflectOut
        self.xorOut = xorOut
        self.check = check
    }

    /// Mask with the low `width` bits set.
    public var mask: UInt64 { width == 64 ? ~0 : (UInt64(1) << UInt64(width)) - 1 }

    /// Number of bytes needed to hold a result (`width` rounded up to whole bytes).
    public var byteWidth: Int { (width + 7) / 8 }

    // MARK: Catalog (reveng names and parameters; check = CRC("123456789"))

    public static let crc8SMBUS = CRCParameters(name: "CRC-8/SMBUS", width: 8, poly: 0x07, initial: 0x00, reflectIn: false, reflectOut: false, xorOut: 0x00, check: 0xF4)
    public static let crc8MAXIMDOW = CRCParameters(name: "CRC-8/MAXIM-DOW", width: 8, poly: 0x31, initial: 0x00, reflectIn: true, reflectOut: true, xorOut: 0x00, check: 0xA1)
    public static let crc16ARC = CRCParameters(name: "CRC-16/ARC", width: 16, poly: 0x8005, initial: 0x0000, reflectIn: true, reflectOut: true, xorOut: 0x0000, check: 0xBB3D)
    /// Also known as CRC-16/CCITT-FALSE, CRC-16/AUTOSAR.
    public static let crc16IBM3740 = CRCParameters(name: "CRC-16/CCITT-FALSE (IBM-3740)", width: 16, poly: 0x1021, initial: 0xFFFF, reflectIn: false, reflectOut: false, xorOut: 0x0000, check: 0x29B1)
    public static let crc16XMODEM = CRCParameters(name: "CRC-16/XMODEM", width: 16, poly: 0x1021, initial: 0x0000, reflectIn: false, reflectOut: false, xorOut: 0x0000, check: 0x31C3)
    public static let crc16KERMIT = CRCParameters(name: "CRC-16/KERMIT", width: 16, poly: 0x1021, initial: 0x0000, reflectIn: true, reflectOut: true, xorOut: 0x0000, check: 0x2189)
    public static let crc16MODBUS = CRCParameters(name: "CRC-16/MODBUS", width: 16, poly: 0x8005, initial: 0xFFFF, reflectIn: true, reflectOut: true, xorOut: 0x0000, check: 0x4B37)
    /// Also known as X-25, CRC-16/ISO-HDLC.
    public static let crc16IBMSDLC = CRCParameters(name: "CRC-16/IBM-SDLC (X-25)", width: 16, poly: 0x1021, initial: 0xFFFF, reflectIn: true, reflectOut: true, xorOut: 0xFFFF, check: 0x906E)
    public static let crc16USB = CRCParameters(name: "CRC-16/USB", width: 16, poly: 0x8005, initial: 0xFFFF, reflectIn: true, reflectOut: true, xorOut: 0xFFFF, check: 0xB4C8)
    /// Also known as CRC-24/OPENPGP.
    public static let crc24OPENPGP = CRCParameters(name: "CRC-24/OPENPGP", width: 24, poly: 0x864CFB, initial: 0xB704CE, reflectIn: false, reflectOut: false, xorOut: 0x000000, check: 0x21CF02)
    /// The common "CRC-32" (zip, PNG, Ethernet).
    public static let crc32ISOHDLC = CRCParameters(name: "CRC-32/ISO-HDLC", width: 32, poly: 0x04C11DB7, initial: 0xFFFFFFFF, reflectIn: true, reflectOut: true, xorOut: 0xFFFFFFFF, check: 0xCBF43926)
    /// Castagnoli CRC-32C.
    public static let crc32ISCSI = CRCParameters(name: "CRC-32C/ISCSI", width: 32, poly: 0x1EDC6F41, initial: 0xFFFFFFFF, reflectIn: true, reflectOut: true, xorOut: 0xFFFFFFFF, check: 0xE3069283)
    public static let crc32BZIP2 = CRCParameters(name: "CRC-32/BZIP2", width: 32, poly: 0x04C11DB7, initial: 0xFFFFFFFF, reflectIn: false, reflectOut: false, xorOut: 0xFFFFFFFF, check: 0xFC891918)
    public static let crc32MPEG2 = CRCParameters(name: "CRC-32/MPEG-2", width: 32, poly: 0x04C11DB7, initial: 0xFFFFFFFF, reflectIn: false, reflectOut: false, xorOut: 0x00000000, check: 0x0376E6E7)
    /// POSIX `cksum` CRC (without the length suffix).
    public static let crc32CKSUM = CRCParameters(name: "CRC-32/CKSUM", width: 32, poly: 0x04C11DB7, initial: 0x00000000, reflectIn: false, reflectOut: false, xorOut: 0xFFFFFFFF, check: 0x765E7680)
    public static let crc32JAMCRC = CRCParameters(name: "CRC-32/JAMCRC", width: 32, poly: 0x04C11DB7, initial: 0xFFFFFFFF, reflectIn: true, reflectOut: true, xorOut: 0x00000000, check: 0x340BC6D9)
    public static let crc64ECMA182 = CRCParameters(name: "CRC-64/ECMA-182", width: 64, poly: 0x42F0E1EBA9EA3693, initial: 0, reflectIn: false, reflectOut: false, xorOut: 0, check: 0x6C40DF5F0B497347)
    public static let crc64XZ = CRCParameters(name: "CRC-64/XZ", width: 64, poly: 0x42F0E1EBA9EA3693, initial: ~0, reflectIn: true, reflectOut: true, xorOut: ~0, check: 0x995DC9BBDF1939FA)

    /// Presets offered in the UI, in display order.
    public static let catalog: [CRCParameters] = [
        crc8SMBUS, crc8MAXIMDOW,
        crc16ARC, crc16IBM3740, crc16XMODEM, crc16KERMIT, crc16MODBUS, crc16IBMSDLC, crc16USB,
        crc24OPENPGP,
        crc32ISOHDLC, crc32ISCSI, crc32BZIP2, crc32MPEG2, crc32CKSUM, crc32JAMCRC,
        crc64ECMA182, crc64XZ,
    ]
}

/// Reverses the low `width` bits of `value`.
@inline(__always)
func crcReflect(_ value: UInt64, width: Int) -> UInt64 {
    value.bitReversed >> UInt64(64 - width)
}

private extension UInt64 {
    var bitReversed: UInt64 {
        var v = self
        v = ((v >> 1) & 0x5555555555555555) | ((v & 0x5555555555555555) << 1)
        v = ((v >> 2) & 0x3333333333333333) | ((v & 0x3333333333333333) << 2)
        v = ((v >> 4) & 0x0F0F0F0F0F0F0F0F) | ((v & 0x0F0F0F0F0F0F0F0F) << 4)
        return v.byteSwapped
    }
}

/// Table-driven CRC engine for any width 1...64.
///
/// Reflected-input CRCs keep the register LSB-aligned and shift right; non-reflected CRCs keep it
/// MSB-aligned in a 64-bit register and shift left, so widths that are not a multiple of 8
/// (and widths below 8) need no special casing.
public struct CRCEngine {
    public let parameters: CRCParameters
    private let table: [UInt64]
    private var register: UInt64

    public init(_ p: CRCParameters) {
        parameters = p
        let w = p.width
        let poly = p.poly & p.mask
        var t = [UInt64](repeating: 0, count: 256)
        if p.reflectIn {
            let rpoly = crcReflect(poly, width: w)
            for i in 0..<256 {
                var c = UInt64(i)
                for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ rpoly : c >> 1 }
                t[i] = c
            }
            register = crcReflect(p.initial & p.mask, width: w)
        } else {
            let shift = UInt64(64 - w)
            let apoly = poly << shift
            for i in 0..<256 {
                var c = UInt64(i) << 56
                for _ in 0..<8 { c = (c & (1 << 63)) != 0 ? (c << 1) ^ apoly : c << 1 }
                t[i] = c
            }
            register = (p.initial & p.mask) << shift
        }
        table = t
    }

    /// Feeds bytes into the CRC.
    public mutating func update(_ buf: UnsafeRawBufferPointer) {
        guard !buf.isEmpty else { return }
        var crc = register
        table.withUnsafeBufferPointer { t in
            if parameters.reflectIn {
                for b in buf { crc = t[Int((crc ^ UInt64(b)) & 0xFF)] ^ (crc >> 8) }
            } else {
                for b in buf { crc = t[Int((crc >> 56) ^ UInt64(b))] ^ (crc << 8) }
            }
        }
        register = crc
    }

    /// Convenience overload for byte arrays.
    public mutating func update(_ bytes: [UInt8]) {
        bytes.withUnsafeBytes { update($0) }
    }

    /// Returns the CRC of all bytes fed so far. Does not change the state.
    public func finalize() -> UInt64 {
        let p = parameters
        let w = p.width
        let value: UInt64
        if p.reflectIn {
            // `register` is the reflected form of the normal register.
            value = p.reflectOut ? register : crcReflect(register, width: w)
        } else {
            let normal = register >> UInt64(64 - w)
            value = p.reflectOut ? crcReflect(normal, width: w) : normal
        }
        return (value ^ p.xorOut) & p.mask
    }

    /// One-shot CRC of `bytes`.
    public static func checksum(_ p: CRCParameters, of bytes: [UInt8]) -> UInt64 {
        var e = CRCEngine(p)
        e.update(bytes)
        return e.finalize()
    }
}
