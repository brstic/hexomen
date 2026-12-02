import Foundation

/// Intel HEX import/export.
///
/// Import policy:
/// - Every non-blank line must be a record starting with ':'; blank lines and surrounding spaces/tabs are ignored.
/// - Byte count, hex syntax and the two's-complement checksum are verified; failures throw `FormatError`
///   with the 1-based line number.
/// - Any record after the 01 EOF record is an error.
/// - A missing EOF record is an **error** by default (it usually means a truncated file); pass
///   `requireEOF: false` to downgrade it to an `ImportIssue.warning`.
/// - Type 02 (segment) addresses wrap inside their 64 KiB segment as the Intel spec mandates; type 04
///   (linear) addresses do not wrap and must stay below 4 GiB.
/// - Start addresses: 03 (CS:IP) is stored linearly as CS*16+IP; 05 is stored as-is. On export to I16HEX a
///   start address is written as CS = (addr >> 16) << 12, IP = addr & 0xFFFF (address-equivalent, the
///   original CS:IP split is not preserved).
public enum IntelHex {
    public enum Variant: String, CaseIterable, Sendable {
        /// 16-bit addresses (data and 01 records only), max 64 KiB.
        case i8hex
        /// 20-bit segmented addresses (02/03 records), max 1 MiB.
        case i16hex
        /// 32-bit linear addresses (04/05 records), max 4 GiB.
        case i32hex

        /// Exclusive upper bound of addressable data.
        public var addressLimit: UInt64 {
            switch self {
            case .i8hex: return 0x1_0000
            case .i16hex: return 0x10_0000
            case .i32hex: return 0x1_0000_0000
            }
        }

        public var displayName: String {
            switch self {
            case .i8hex: return "I8HEX"
            case .i16hex: return "I16HEX"
            case .i32hex: return "I32HEX"
            }
        }
    }

    // MARK: Import

    public static func parse(_ text: String, policy: ConflictPolicy = .fail, requireEOF: Bool = true) throws -> ImportResult {
        try parse(reader: MemoryReader(Array(text.utf8)), policy: policy, requireEOF: requireEOF)
    }

    public static func parse(reader: any ByteReader,
                             policy: ConflictPolicy = .fail,
                             requireEOF: Bool = true,
                             cancel: CancellationToken? = nil,
                             progress: ((Int64, Int64) -> Void)? = nil) throws -> ImportResult {
        var builder = AddressedImageBuilder(policy: policy)
        var base: UInt64 = 0
        var segmentMode = false
        var eofLine: Int?
        var lastLine = 0

        try RecordText.forEachLine(reader: reader, cancel: cancel, progress: progress) { lineNo, line in
            lastLine = lineNo
            if line.isEmpty { return }
            if let e = eofLine {
                throw FormatError(line: lineNo, message: "Data after the end-of-file record (line \(e)).")
            }
            guard line[0] == UInt8(ascii: ":") else {
                throw FormatError(line: lineNo, message: "Record does not start with ':'.")
            }
            let bytes = try RecordText.decodeHex(line, from: 1, lineNo: lineNo)
            guard bytes.count >= 5 else {
                throw FormatError(line: lineNo, message: "Record is too short (needs at least byte count, address, type and checksum).")
            }
            let count = Int(bytes[0])
            guard bytes.count == count + 5 else {
                throw FormatError(line: lineNo, message: "Byte count says \(count) data bytes but the record contains \(bytes.count - 5).")
            }
            let sum = bytes.dropLast().reduce(UInt8(0)) { $0 &+ $1 }
            let expected = UInt8(0) &- sum
            guard expected == bytes[bytes.count - 1] else {
                throw FormatError(line: lineNo, message: "Checksum mismatch: record has \(RecordText.hex(bytes[bytes.count - 1])), expected \(RecordText.hex(expected)).")
            }
            let offset = UInt64(bytes[1]) << 8 | UInt64(bytes[2])
            let type = bytes[3]
            let data = Array(bytes[4..<(4 + count)])
            func requireCount(_ n: Int, _ name: String) throws {
                guard count == n else {
                    throw FormatError(line: lineNo, message: "\(name) record must have \(n) data bytes (has \(count)).")
                }
            }
            switch type {
            case 0x00:
                if segmentMode {
                    let firstLen = min(count, Int(0x1_0000 - offset))
                    try builder.add(address: base + offset, bytes: Array(data[0..<firstLen]), line: lineNo)
                    if firstLen < count {
                        builder.warn(line: lineNo, "Data record wraps around the end of its 64 KiB segment.")
                        try builder.add(address: base, bytes: Array(data[firstLen...]), line: lineNo)
                    }
                } else {
                    let addr = base + offset
                    guard addr + UInt64(count) <= 0x1_0000_0000 else {
                        throw FormatError(line: lineNo, message: "Data record extends beyond the 32-bit address space.")
                    }
                    try builder.add(address: addr, bytes: data, line: lineNo)
                }
            case 0x01:
                try requireCount(0, "End-of-file")
                eofLine = lineNo
            case 0x02:
                try requireCount(2, "Extended segment address")
                base = (UInt64(data[0]) << 8 | UInt64(data[1])) << 4
                segmentMode = true
            case 0x03:
                try requireCount(4, "Start segment address")
                let cs = UInt64(data[0]) << 8 | UInt64(data[1])
                let ip = UInt64(data[2]) << 8 | UInt64(data[3])
                setStart(cs * 16 + ip, &builder, lineNo)
            case 0x04:
                try requireCount(2, "Extended linear address")
                base = (UInt64(data[0]) << 8 | UInt64(data[1])) << 16
                segmentMode = false
            case 0x05:
                try requireCount(4, "Start linear address")
                let v = data.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                setStart(v, &builder, lineNo)
            default:
                throw FormatError(line: lineNo, message: "Unknown record type \(RecordText.hex(type)).")
            }
        }
        if eofLine == nil {
            if requireEOF {
                throw FormatError(line: max(lastLine, 1), message: "Missing end-of-file record (:00000001FF); the file may be truncated.")
            }
            builder.warn(line: max(lastLine, 1), "Missing end-of-file record.")
        }
        let image = try builder.build()
        return ImportResult(image: image, issues: builder.issues)
    }

    private static func setStart(_ value: UInt64, _ builder: inout AddressedImageBuilder, _ line: Int) {
        if let old = builder.startAddress, old != value {
            builder.warn(line: line, String(format: "Start address redefined (0x%llX → 0x%llX); the last one is used.", old, value))
        }
        builder.startAddress = value
    }

    // MARK: Export

    /// Smallest variant that can hold the image's data and start address.
    public static func smallestVariant(for image: AddressedImage) -> Variant? {
        let end = max(image.endAddress ?? 0, image.startAddress.map { $0 + 1 } ?? 0)
        if end <= Variant.i8hex.addressLimit && image.startAddress == nil { return .i8hex }
        if end <= Variant.i16hex.addressLimit { return .i16hex }
        if end <= Variant.i32hex.addressLimit { return .i32hex }
        return nil
    }

    /// Exports `image`. Data records never cross a 64 KiB boundary; holes are skipped.
    /// Throws `ImageExportError` when data or start address do not fit `variant`.
    /// I8HEX has no start-address record: exporting an image with a start address throws unless
    /// `includeStartAddress` is false.
    public static func export(_ image: AddressedImage,
                              variant: Variant = .i32hex,
                              bytesPerRecord: Int = 16,
                              lineEnding: LineEnding = .lf,
                              includeStartAddress: Bool = true) throws -> String {
        guard (1...255).contains(bytesPerRecord) else {
            throw ImageExportError.invalidBytesPerRecord(bytesPerRecord, maximum: 255)
        }
        let limit = variant.addressLimit
        if let last = image.segments.last, last.endAddress > limit {
            throw ImageExportError.addressOutOfRange(address: last.endAddress - 1, limit: limit, format: variant.displayName)
        }
        let start = includeStartAddress ? image.startAddress : nil
        if let s = start {
            if variant == .i8hex { throw ImageExportError.startAddressNotRepresentable(address: s, format: variant.displayName) }
            if s >= limit { throw ImageExportError.addressOutOfRange(address: s, limit: limit, format: variant.displayName) }
        }

        var out = ""
        out.reserveCapacity(Int(image.dataByteCount) * 2 + Int(image.dataByteCount) / bytesPerRecord * 14 + 64)
        let eol = lineEnding.rawValue
        func record(_ type: UInt8, _ address: UInt16, _ data: ArraySlice<UInt8>) {
            var sum = UInt8(truncatingIfNeeded: data.count) &+ UInt8(address >> 8) &+ UInt8(address & 0xFF) &+ type
            out.append(":")
            RecordText.appendHex(UInt8(truncatingIfNeeded: data.count), to: &out)
            RecordText.appendHex(UInt8(address >> 8), to: &out)
            RecordText.appendHex(UInt8(address & 0xFF), to: &out)
            RecordText.appendHex(type, to: &out)
            for b in data {
                RecordText.appendHex(b, to: &out)
                sum = sum &+ b
            }
            RecordText.appendHex(UInt8(0) &- sum, to: &out)
            out.append(eol)
        }

        var currentPage: UInt64 = 0
        for seg in image.segments {
            var pos = seg.address
            while pos < seg.endAddress {
                let page = pos >> 16
                if page != currentPage {
                    switch variant {
                    case .i8hex: break // unreachable: range validated above
                    case .i16hex: record(0x02, 0, ArraySlice(be16(UInt16(page << 12))))
                    case .i32hex: record(0x04, 0, ArraySlice(be16(UInt16(page))))
                    }
                    currentPage = page
                }
                let toBoundary = 0x1_0000 - (pos & 0xFFFF)
                let n = Int(min(UInt64(bytesPerRecord), seg.endAddress - pos, toBoundary))
                let from = Int(pos - seg.address)
                record(0x00, UInt16(pos & 0xFFFF), seg.bytes[from..<(from + n)])
                pos += UInt64(n)
            }
        }
        if let s = start {
            switch variant {
            case .i8hex: break
            case .i16hex: record(0x03, 0, ArraySlice(be16(UInt16((s >> 16) << 12)) + be16(UInt16(s & 0xFFFF))))
            case .i32hex: record(0x05, 0, ArraySlice(be16(UInt16(s >> 16)) + be16(UInt16(s & 0xFFFF))))
            }
        }
        record(0x01, 0, [])
        return out
    }

    private static func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
}
