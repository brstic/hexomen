import Foundation

/// Motorola S-record import/export.
///
/// Import policy:
/// - S0 header payload is stored in `AddressedImage.header` (a second S0 is a warning and ignored).
/// - S1/S2/S3 carry data with 16/24/32-bit addresses. S4 is reserved and rejected.
/// - S5/S6 count records are verified against the number of data records seen so far (mismatch = error).
/// - S7/S8/S9 terminate the file and carry the start address, stored as given (including 0, because the
///   format cannot distinguish "no start address" from 0). Records after termination are an error.
/// - A termination type that does not pair with the widest data record type (S1↔S9, S2↔S8, S3↔S7) is a
///   **warning**, not an error: many real tools emit S9 after S2/S3 data and the addresses are unambiguous.
/// - A missing termination record is an **error** by default (likely truncation); `requireTermination: false`
///   downgrades it to a warning.
/// - Byte count and checksum (ones' complement of the sum of count, address and data) are verified.
public enum SRecord {
    public enum AddressSize: Sendable, CaseIterable {
        /// Smallest size that fits all data and the start address.
        case auto
        case bits16, bits24, bits32

        var byteCount: Int {
            switch self {
            case .auto, .bits32: return 4
            case .bits16: return 2
            case .bits24: return 3
            }
        }

        var limit: UInt64 { UInt64(1) << UInt64(byteCount * 8) }
        var dataType: Int { byteCount - 1 }      // S1/S2/S3
        var terminationType: Int { 11 - byteCount } // S9/S8/S7
        var displayName: String { "S\(dataType) (\(byteCount * 8)-bit)" }
    }

    // MARK: Import

    public static func parse(_ text: String, policy: ConflictPolicy = .fail, requireTermination: Bool = true) throws -> ImportResult {
        try parse(reader: MemoryReader(Array(text.utf8)), policy: policy, requireTermination: requireTermination)
    }

    public static func parse(reader: any ByteReader,
                             policy: ConflictPolicy = .fail,
                             requireTermination: Bool = true,
                             cancel: CancellationToken? = nil,
                             progress: ((Int64, Int64) -> Void)? = nil) throws -> ImportResult {
        var builder = AddressedImageBuilder(policy: policy)
        var dataRecords = 0
        var widestDataType = 0
        var terminationLine: Int?
        var lastLine = 0

        try RecordText.forEachLine(reader: reader, cancel: cancel, progress: progress) { lineNo, line in
            lastLine = lineNo
            if line.isEmpty { return }
            if let t = terminationLine {
                throw FormatError(line: lineNo, message: "Record after the termination record (line \(t)).")
            }
            guard line[0] == UInt8(ascii: "S") || line[0] == UInt8(ascii: "s") else {
                throw FormatError(line: lineNo, message: "Record does not start with 'S'.")
            }
            guard line.count >= 2, let type = RecordText.nibble(line[1]), type <= 9 else {
                throw FormatError(line: lineNo, message: "Missing or invalid record type after 'S'.")
            }
            let addrLen: Int
            switch type {
            case 0, 1, 5, 9: addrLen = 2
            case 2, 6, 8: addrLen = 3
            case 3, 7: addrLen = 4
            default: throw FormatError(line: lineNo, message: "Record type S4 is reserved and not supported.")
            }
            let bytes = try RecordText.decodeHex(line, from: 2, lineNo: lineNo)
            guard !bytes.isEmpty else { throw FormatError(line: lineNo, message: "Record has no byte count.") }
            let count = Int(bytes[0])
            guard bytes.count - 1 == count else {
                throw FormatError(line: lineNo, message: "Byte count says \(count) bytes but the record contains \(bytes.count - 1).")
            }
            guard count >= addrLen + 1 else {
                throw FormatError(line: lineNo, message: "Byte count \(count) is too small for S\(type) (needs at least \(addrLen + 1)).")
            }
            let sum = bytes.dropLast().reduce(UInt8(0)) { $0 &+ $1 }
            let expected = ~sum
            guard bytes[bytes.count - 1] == expected else {
                throw FormatError(line: lineNo, message: "Checksum mismatch: record has \(RecordText.hex(bytes[bytes.count - 1])), expected \(RecordText.hex(expected)).")
            }
            let address = bytes[1...addrLen].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            let data = Array(bytes[(1 + addrLen)..<(bytes.count - 1)])
            switch type {
            case 0:
                if builder.header == nil { builder.header = data } else { builder.warn(line: lineNo, "Additional S0 header ignored.") }
            case 1, 2, 3:
                let limit = UInt64(1) << UInt64(addrLen * 8)
                guard address + UInt64(data.count) <= limit else {
                    throw FormatError(line: lineNo, message: "S\(type) data extends beyond its \(addrLen * 8)-bit address range.")
                }
                try builder.add(address: address, bytes: data, line: lineNo)
                dataRecords += 1
                widestDataType = max(widestDataType, Int(type))
            case 5, 6:
                guard data.isEmpty else {
                    throw FormatError(line: lineNo, message: "S\(type) count record must not contain data.")
                }
                guard address == UInt64(dataRecords) else {
                    throw FormatError(line: lineNo, message: "Count record says \(address) data records, but \(dataRecords) were read.")
                }
            default: // 7, 8, 9
                if !data.isEmpty { builder.warn(line: lineNo, "Termination record contains unexpected data; ignored.") }
                builder.startAddress = address
                terminationLine = lineNo
                if widestDataType != 0 && Int(type) != 10 - widestDataType {
                    builder.warn(line: lineNo, "Termination record S\(type) does not match S\(widestDataType) data records (expected S\(10 - widestDataType)).")
                }
            }
        }
        if terminationLine == nil {
            if requireTermination {
                throw FormatError(line: max(lastLine, 1), message: "Missing termination record (S7/S8/S9); the file may be truncated.")
            }
            builder.warn(line: max(lastLine, 1), "Missing termination record.")
        }
        let image = try builder.build()
        return ImportResult(image: image, issues: builder.issues)
    }

    // MARK: Export

    /// Address size `.auto` resolves to for `image`.
    public static func resolvedAddressSize(for image: AddressedImage) -> AddressSize {
        let maxAddr = max((image.endAddress ?? 1) - 1, image.startAddress ?? 0)
        if maxAddr < AddressSize.bits16.limit { return .bits16 }
        if maxAddr < AddressSize.bits24.limit { return .bits24 }
        return .bits32
    }

    /// Exports `image`.
    /// - Parameters:
    ///   - header: S0 payload; nil uses `image.header`, and an empty header is written when both are nil.
    ///   - includeHeader: write an S0 record.
    ///   - includeCount: write S5 (≤ 0xFFFF records) or S6 (≤ 0xFFFFFF); omitted silently beyond that.
    /// The termination record matches the address size and carries `startAddress ?? 0`.
    public static func export(_ image: AddressedImage,
                              addressSize: AddressSize = .auto,
                              header: [UInt8]? = nil,
                              includeHeader: Bool = true,
                              includeCount: Bool = true,
                              bytesPerRecord: Int = 16,
                              lineEnding: LineEnding = .lf) throws -> String {
        let size = addressSize == .auto ? resolvedAddressSize(for: image) : addressSize
        let addrLen = size.byteCount
        let maxData = 255 - addrLen - 1
        guard (1...maxData).contains(bytesPerRecord) else {
            throw ImageExportError.invalidBytesPerRecord(bytesPerRecord, maximum: maxData)
        }
        if let last = image.segments.last, last.endAddress > size.limit {
            throw ImageExportError.addressOutOfRange(address: last.endAddress - 1, limit: size.limit, format: size.displayName)
        }
        if let s = image.startAddress, s >= size.limit {
            throw ImageExportError.addressOutOfRange(address: s, limit: size.limit, format: size.displayName)
        }
        let headerBytes = header ?? image.header ?? []
        guard headerBytes.count <= 252 else {
            throw ImageExportError.headerTooLong(headerBytes.count, maximum: 252)
        }

        var out = ""
        let eol = lineEnding.rawValue
        func record(_ type: Int, _ address: UInt64, _ aLen: Int, _ data: ArraySlice<UInt8>) {
            let count = UInt8(aLen + data.count + 1)
            out.append("S")
            out.append(Character(String(type)))
            RecordText.appendHex(count, to: &out)
            var sum = count
            for i in stride(from: aLen - 1, through: 0, by: -1) {
                let b = UInt8(truncatingIfNeeded: address >> UInt64(i * 8))
                RecordText.appendHex(b, to: &out)
                sum = sum &+ b
            }
            for b in data {
                RecordText.appendHex(b, to: &out)
                sum = sum &+ b
            }
            RecordText.appendHex(~sum, to: &out)
            out.append(eol)
        }

        if includeHeader { record(0, 0, 2, ArraySlice(headerBytes)) }
        var dataRecords = 0
        for seg in image.segments {
            var from = 0
            while from < seg.bytes.count {
                let n = min(bytesPerRecord, seg.bytes.count - from)
                record(size.dataType, seg.address + UInt64(from), addrLen, seg.bytes[from..<(from + n)])
                from += n
                dataRecords += 1
            }
        }
        if includeCount {
            if dataRecords <= 0xFFFF { record(5, UInt64(dataRecords), 2, []) }
            else if dataRecords <= 0xFF_FFFF { record(6, UInt64(dataRecords), 3, []) }
        }
        record(size.terminationType, image.startAddress ?? 0, addrLen, [])
        return out
    }
}
