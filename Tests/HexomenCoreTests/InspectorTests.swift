import XCTest
@testable import HexomenCore

final class InspectorTests: XCTestCase {
    let le = InspectorOptions(byteOrder: .little)
    let be = InspectorOptions(byteOrder: .big)
    let leHex = InspectorOptions(byteOrder: .little, integersAsHex: true)

    func conv(_ id: String) -> any DataConverter {
        guard let c = ConverterRegistry.builtIns.first(where: { $0.identifier == id }) else {
            XCTFail("missing converter \(id)")
            return BinaryConverter()
        }
        return c
    }

    func dec(_ id: String, _ bytes: [UInt8], _ o: InspectorOptions? = nil) -> DecodeResult {
        conv(id).decode(bytes, options: o ?? le)
    }

    func enc(_ id: String, _ text: String, _ o: InspectorOptions? = nil) -> Result<[UInt8], ConverterError> {
        conv(id).encode(text, available: [], options: o ?? le)
    }

    func assertInvalid(_ r: DecodeResult, contains s: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case let .invalid(msg) = r else { return XCTFail("expected invalid, got \(r)", file: file, line: line) }
        XCTAssertTrue(msg.lowercased().contains(s.lowercased()), "“\(msg)” lacks “\(s)”", file: file, line: line)
    }

    func assertFails(_ r: Result<[UInt8], ConverterError>, file: StaticString = #filePath, line: UInt = #line) {
        if case let .success(b) = r { XCTFail("expected failure, got \(b)", file: file, line: line) }
    }

    // MARK: Registry

    func testBuiltInOrder() {
        XCTAssertEqual(ConverterRegistry.builtIns.map(\.identifier), [
            "binary", "int8", "uint8", "int16", "uint16", "int24", "uint24", "int32", "uint32", "int64", "uint64",
            "sleb128", "uleb128", "float32", "float64", "char", "utf8", "utf16", "dosdate", "dostime", "dosdatetime",
            "unixtime32", "unixtime64", "filetime", "oledate", "guid",
        ])
        XCTAssertEqual(Set(ConverterRegistry.builtIns.map(\.identifier)).count, ConverterRegistry.builtIns.count)
        XCTAssertFalse(conv("guid").usesByteOrder)
        XCTAssertFalse(conv("int8").usesByteOrder)
        XCTAssertTrue(conv("int16").usesByteOrder)
        XCTAssertFalse(conv("oledate").isEditable)
    }

    func testPluginLoadingAndVersionRejection() throws {
        ConverterRegistry.removeAllRegistered()
        defer { ConverterRegistry.removeAllRegistered() }

        enum FuturePlugin: DataConverterPlugin {
            static var interfaceVersion: Int { 99 }
            static func makeConverters() -> [any DataConverter] { [BitCountConverter()] }
        }
        XCTAssertThrowsError(try ConverterRegistry.load(plugin: FuturePlugin.self)) { e in
            XCTAssertEqual(e as? PluginLoadError, .unsupportedInterfaceVersion(found: 99, supported: [1]))
        }
        XCTAssertEqual(ConverterRegistry.all.count, ConverterRegistry.builtIns.count)

        enum ClashPlugin: DataConverterPlugin {
            static var interfaceVersion: Int { 1 }
            static func makeConverters() -> [any DataConverter] { [IntegerConverter(width: 2, signed: true)] }
        }
        XCTAssertThrowsError(try ConverterRegistry.load(plugin: ClashPlugin.self)) { e in
            XCTAssertEqual(e as? PluginLoadError, .duplicateIdentifier("int16"))
        }

        try ConverterRegistry.load(plugin: ExampleBitCountPlugin.self)
        XCTAssertEqual(ConverterRegistry.all.last?.identifier, "example.bitcount")
        XCTAssertEqual(ConverterRegistry.all.count, ConverterRegistry.builtIns.count + 1)
        let bc = try XCTUnwrap(ConverterRegistry.converter(withIdentifier: "example.bitcount"))
        XCTAssertEqual(bc.decode([0b1011_0000], options: le), .value("3 bits set, odd parity", width: 1))
        XCTAssertEqual(bc.decode([], options: le), .insufficientBytes(needed: 1))
        XCTAssertFalse(bc.isEditable)
        assertFails(bc.encode("1", available: [0], options: le))
        // Re-registering replaces rather than duplicates.
        XCTAssertTrue(ConverterRegistry.register(BitCountConverter()))
        XCTAssertEqual(ConverterRegistry.all.count, ConverterRegistry.builtIns.count + 1)
        XCTAssertFalse(ConverterRegistry.register(BinaryConverter()))
    }

    // MARK: Integers

    func testUInt16ByteOrder() {
        let b: [UInt8] = [0x34, 0x12, 0xFF]
        XCTAssertEqual(dec("uint16", b, le), .value("4660", width: 2))
        XCTAssertEqual(dec("uint16", b, be), .value("13330", width: 2))
        XCTAssertEqual(dec("uint16", b, leHex), .value("0x1234", width: 2))
        XCTAssertEqual(dec("uint16", b, InspectorOptions(byteOrder: .big, integersAsHex: true)), .value("0x3412", width: 2))
    }

    func testInt24SignExtension() {
        XCTAssertEqual(dec("int24", [0x00, 0x00, 0x80]), .value("-8388608", width: 3))
        XCTAssertEqual(dec("uint24", [0x00, 0x00, 0x80]), .value("8388608", width: 3))
        XCTAssertEqual(dec("int24", [0xFF, 0xFF, 0xFF]), .value("-1", width: 3))
        XCTAssertEqual(dec("int24", [0xFF, 0xFF, 0x7F]), .value("8388607", width: 3))
        XCTAssertEqual(dec("int24", [0xFF, 0xFF, 0xFF], leHex), .value("0xFFFFFF", width: 3))
        XCTAssertEqual(dec("uint24", [0xFF, 0x00, 0x00], leHex), .value("0x0000FF", width: 3))
    }

    func testSignedAndHexDisplay() {
        XCTAssertEqual(dec("int8", [0x80]), .value("-128", width: 1))
        XCTAssertEqual(dec("int8", [0xFF], leHex), .value("0xFF", width: 1))
        XCTAssertEqual(dec("int64", [UInt8](repeating: 0xFF, count: 8)), .value("-1", width: 8))
        XCTAssertEqual(dec("uint64", [UInt8](repeating: 0xFF, count: 8)), .value("18446744073709551615", width: 8))
        XCTAssertEqual(dec("int32", [0x00, 0x00, 0x00, 0x80]), .value("-2147483648", width: 4))
        XCTAssertEqual(dec("int32", [1, 0, 0, 0], leHex), .value("0x00000001", width: 4))
    }

    func testIntegerEncoding() {
        XCTAssertEqual(enc("uint16", "0x1234", le), .success([0x34, 0x12]))
        XCTAssertEqual(enc("uint16", "0x1234", be), .success([0x12, 0x34]))
        XCTAssertEqual(enc("uint16", "4660"), .success([0x34, 0x12]))
        XCTAssertEqual(enc("int8", "-128"), .success([0x80]))
        XCTAssertEqual(enc("int8", "0xFF"), .success([0xFF]))
        XCTAssertEqual(enc("int8", "-0x80"), .success([0x80]))
        XCTAssertEqual(enc("int24", "-8388608"), .success([0x00, 0x00, 0x80]))
        XCTAssertEqual(enc("uint8", " 255 "), .success([0xFF]))
        XCTAssertEqual(enc("int64", "-9223372036854775808"), .success([0, 0, 0, 0, 0, 0, 0, 0x80]))
        XCTAssertEqual(enc("uint64", "18446744073709551615"), .success([UInt8](repeating: 0xFF, count: 8)))
        XCTAssertEqual(enc("uint8", "-0"), .success([0]))
    }

    func testIntegerRangeRejection() {
        assertFails(enc("uint8", "256"))
        assertFails(enc("uint8", "-1"))
        assertFails(enc("int8", "-129"))
        assertFails(enc("int8", "128"))
        assertFails(enc("int8", "0x100"))
        assertFails(enc("int16", "12abc"))
        assertFails(enc("int16", ""))
        assertFails(enc("int16", "-"))
        assertFails(enc("int16", "0x"))
        assertFails(enc("int16", "1 2"))
        assertFails(enc("int16", "1.5"))
        assertFails(enc("uint64", "18446744073709551616"))
        assertFails(enc("int64", "9223372036854775808"))
        assertFails(enc("uint24", "16777216"))
        assertFails(enc("int32", "٣"))  // non-ASCII digit
        if case let .failure(e) = enc("uint8", "256") { XCTAssertTrue(e.message.contains("0 to 255")) }
    }

    func testInsufficientBytes() {
        XCTAssertEqual(dec("uint16", [0x01]), .insufficientBytes(needed: 2))
        XCTAssertEqual(dec("int24", [0x01, 0x02]), .insufficientBytes(needed: 3))
        XCTAssertEqual(dec("uint64", [1, 2, 3, 4]), .insufficientBytes(needed: 8))
        XCTAssertEqual(dec("float32", [1, 2]), .insufficientBytes(needed: 4))
        XCTAssertEqual(dec("float64", [1, 2, 3, 4]), .insufficientBytes(needed: 8))
        XCTAssertEqual(dec("guid", [UInt8](repeating: 0, count: 15)), .insufficientBytes(needed: 16))
        XCTAssertEqual(dec("binary", []), .insufficientBytes(needed: 1))
        XCTAssertEqual(dec("uleb128", []), .insufficientBytes(needed: 1))
        XCTAssertEqual(dec("utf16", [0x41]), .insufficientBytes(needed: 2))
        XCTAssertEqual(dec("filetime", [0, 0]), .insufficientBytes(needed: 8))
        XCTAssertEqual(dec("dosdatetime", [0, 0]), .insufficientBytes(needed: 4))
        XCTAssertEqual(dec("utf8", []), .insufficientBytes(needed: 1))
    }

    // MARK: Binary

    func testBinary() {
        XCTAssertEqual(dec("binary", [0x48, 0xFF]), .value("01001000", width: 1))
        XCTAssertEqual(enc("binary", "0100 1000"), .success([0x48]))
        assertFails(enc("binary", "0100100"))
        assertFails(enc("binary", "01001002"))
    }

    // MARK: LEB128

    func testULEB128() {
        XCTAssertEqual(dec("uleb128", [0xE5, 0x8E, 0x26, 0xFF]), .value("624485", width: 3))
        XCTAssertEqual(dec("uleb128", [0x00]), .value("0", width: 1))
        XCTAssertEqual(dec("uleb128", [0x80, 0x00]), .value("0", width: 2))  // non-minimal still decodes
        assertInvalid(dec("uleb128", [0x80]), contains: "incomplete")
        assertInvalid(dec("uleb128", [0xFF, 0xFF]), contains: "incomplete")
        let max: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01]
        XCTAssertEqual(dec("uleb128", max), .value("18446744073709551615", width: 10))
        assertInvalid(dec("uleb128", Array(max.dropLast()) + [0x02]), contains: "overflow")
        assertInvalid(dec("uleb128", [UInt8](repeating: 0x80, count: 11)), contains: "overflow")
        XCTAssertEqual(enc("uleb128", "624485"), .success([0xE5, 0x8E, 0x26]))
        XCTAssertEqual(enc("uleb128", "0"), .success([0x00]))
        XCTAssertEqual(enc("uleb128", "18446744073709551615"), .success(max))
        assertFails(enc("uleb128", "-1"))
        XCTAssertEqual(dec("uleb128", [0xE5, 0x8E, 0x26], leHex), .value("0x98765", width: 3))
    }

    func testSLEB128() {
        XCTAssertEqual(dec("sleb128", [0x7F]), .value("-1", width: 1))
        XCTAssertEqual(dec("sleb128", [0x80, 0x7F]), .value("-128", width: 2))
        XCTAssertEqual(dec("sleb128", [0x3F]), .value("63", width: 1))
        XCTAssertEqual(dec("sleb128", [0xC0, 0x00]), .value("64", width: 2))
        XCTAssertEqual(dec("sleb128", [0xC0, 0xBB, 0x78]), .value("-123456", width: 3))
        let minV: [UInt8] = [0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x7F]
        XCTAssertEqual(dec("sleb128", minV), .value("-9223372036854775808", width: 10))
        let maxV: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
        XCTAssertEqual(dec("sleb128", maxV), .value("9223372036854775807", width: 10))
        assertInvalid(dec("sleb128", Array(maxV.dropLast()) + [0x01]), contains: "overflow")
        assertInvalid(dec("sleb128", [0x80, 0x80]), contains: "incomplete")
        XCTAssertEqual(enc("sleb128", "-1"), .success([0x7F]))
        XCTAssertEqual(enc("sleb128", "-128"), .success([0x80, 0x7F]))
        XCTAssertEqual(enc("sleb128", "64"), .success([0xC0, 0x00]))
        XCTAssertEqual(enc("sleb128", "-123456"), .success([0xC0, 0xBB, 0x78]))
        XCTAssertEqual(enc("sleb128", "-9223372036854775808"), .success(minV))
        XCTAssertEqual(dec("sleb128", [0x80, 0x7F], leHex), .value("-0x80", width: 2))
    }

    // MARK: Floats

    func testFloat32() {
        XCTAssertEqual(dec("float32", [0x00, 0x00, 0x80, 0x3F]), .value("1", width: 4))
        XCTAssertEqual(dec("float32", [0x3F, 0x80, 0x00, 0x00], be), .value("1", width: 4))
        // HxD 2.5 golden value (user screenshot): bytes 30 00 00 00 -> 6.72623262875912E-44
        XCTAssertEqual(dec("float32", [0x30, 0x00, 0x00, 0x00]), .value("6.72623262875912e-44", width: 4))
        XCTAssertEqual(dec("float32", [0x00, 0x00, 0xC0, 0x7F]), .value("NaN (0x7FC00000)", width: 4))
        XCTAssertEqual(dec("float32", [0x01, 0x00, 0x80, 0x7F]), .value("sNaN (0x7F800001)", width: 4))
        XCTAssertEqual(dec("float32", [0x00, 0x00, 0x80, 0x7F]), .value("+Inf", width: 4))
        XCTAssertEqual(dec("float32", [0x00, 0x00, 0x80, 0xFF]), .value("-Inf", width: 4))
        XCTAssertEqual(dec("float32", [0x00, 0x00, 0x00, 0x80]), .value("-0", width: 4))
        XCTAssertEqual(dec("float32", [0x00, 0x00, 0x00, 0x00]), .value("0", width: 4))
        XCTAssertEqual(dec("float32", [0xDB, 0x0F, 0x49, 0x40]), .value("3.14159274101257", width: 4))

        XCTAssertEqual(enc("float32", "nan"), .success([0x00, 0x00, 0xC0, 0x7F]))
        XCTAssertEqual(enc("float32", "NaN (0x7F800001)"), .success([0x01, 0x00, 0x80, 0x7F]))
        XCTAssertEqual(enc("float32", "inf"), .success([0x00, 0x00, 0x80, 0x7F]))
        XCTAssertEqual(enc("float32", "-inf"), .success([0x00, 0x00, 0x80, 0xFF]))
        XCTAssertEqual(enc("float32", "-0"), .success([0x00, 0x00, 0x00, 0x80]))
        XCTAssertEqual(enc("float32", "1", be), .success([0x3F, 0x80, 0x00, 0x00]))
        assertFails(enc("float32", "1e50"))
        assertFails(enc("float32", "abc"))
        assertFails(enc("float32", "1.0x"))
        assertFails(enc("float32", "NaN (0x3F800000)"))
    }

    func testFloat64() {
        XCTAssertEqual(dec("float64", [0, 0, 0, 0, 0, 0, 0xF0, 0x3F]), .value("1.0", width: 8))
        XCTAssertEqual(dec("float64", [0, 0, 0, 0, 0, 0, 0xF8, 0x7F]), .value("NaN (0x7FF8000000000000)", width: 8))
        XCTAssertEqual(dec("float64", [0, 0, 0, 0, 0, 0, 0, 0x80]), .value("-0", width: 8))
        XCTAssertEqual(enc("float64", "0.1"), .success([0x9A, 0x99, 0x99, 0x99, 0x99, 0x99, 0xB9, 0x3F]))
        XCTAssertEqual(enc("float64", "-0"), .success([0, 0, 0, 0, 0, 0, 0, 0x80]))
        assertFails(enc("float64", "1e400"))
    }

    // MARK: Text

    func testChar() {
        XCTAssertEqual(dec("char", [0x41]), .value("A", width: 1))
        XCTAssertEqual(dec("char", [0x0A]), .value("\\x0A", width: 1))
        XCTAssertEqual(dec("char", [0x80]), .value("€", width: 1))
        XCTAssertEqual(dec("char", [0x81]), .value("\\x81", width: 1))
        XCTAssertEqual(dec("char", [0xC1], InspectorOptions(codePage: .ebcdic037)), .value("A", width: 1))
        XCTAssertEqual(enc("char", "€"), .success([0x80]))
        XCTAssertEqual(enc("char", "\\x0a"), .success([0x0A]))
        XCTAssertEqual(enc("char", "A", InspectorOptions(codePage: .ebcdic037)), .success([0xC1]))
        assertFails(enc("char", "AB"))
        assertFails(enc("char", "€", InspectorOptions(codePage: .ascii)))
        assertFails(enc("char", "😀"))
    }

    func testUTF8() {
        XCTAssertEqual(dec("utf8", [0x41]), .value("U+0041 A", width: 1))
        XCTAssertEqual(dec("utf8", [0xC3, 0xA9]), .value("U+00E9 é", width: 2))
        XCTAssertEqual(dec("utf8", [0xE2, 0x82, 0xAC]), .value("U+20AC €", width: 3))
        XCTAssertEqual(dec("utf8", [0xF0, 0x9F, 0x98, 0x80]), .value("U+1F600 😀", width: 4))
        XCTAssertEqual(dec("utf8", [0x0A]), .value("U+000A", width: 1))
        assertInvalid(dec("utf8", [0xC0, 0x80]), contains: "overlong")
        assertInvalid(dec("utf8", [0xE0, 0x80, 0x80]), contains: "overlong")
        assertInvalid(dec("utf8", [0xF0, 0x80, 0x80, 0x80]), contains: "overlong")
        assertInvalid(dec("utf8", [0xED, 0xA0, 0x80]), contains: "surrogate")
        assertInvalid(dec("utf8", [0xF4, 0x90, 0x80, 0x80]), contains: "10FFFF")
        assertInvalid(dec("utf8", [0xE2, 0x82]), contains: "truncated")
        assertInvalid(dec("utf8", [0x80]), contains: "continuation")
        assertInvalid(dec("utf8", [0xC3, 0x41]), contains: "continuation")
        assertInvalid(dec("utf8", [0xFF]), contains: "lead")
        XCTAssertEqual(enc("utf8", "€"), .success([0xE2, 0x82, 0xAC]))
        XCTAssertEqual(enc("utf8", "U+1F600"), .success([0xF0, 0x9F, 0x98, 0x80]))
        XCTAssertEqual(enc("utf8", "u+e9 é"), .success([0xC3, 0xA9]))
        assertFails(enc("utf8", "U+D800"))
        assertFails(enc("utf8", "U+110000"))
        assertFails(enc("utf8", "ab"))
        assertFails(enc("utf8", ""))
        assertFails(enc("utf8", "U+12G4"))
    }

    func testUTF16() {
        XCTAssertEqual(dec("utf16", [0x41, 0x00]), .value("U+0041 A", width: 2))
        XCTAssertEqual(dec("utf16", [0x00, 0x41], be), .value("U+0041 A", width: 2))
        XCTAssertEqual(dec("utf16", [0x3D, 0xD8, 0x00, 0xDE]), .value("U+1F600 😀 (D83D DE00)", width: 4))
        XCTAssertEqual(dec("utf16", [0xD8, 0x3D, 0xDE, 0x00], be), .value("U+1F600 😀 (D83D DE00)", width: 4))
        assertInvalid(dec("utf16", [0x3D, 0xD8]), contains: "truncated")
        assertInvalid(dec("utf16", [0x3D, 0xD8, 0x41, 0x00]), contains: "unpaired high")
        assertInvalid(dec("utf16", [0x00, 0xDE]), contains: "unpaired low")
        XCTAssertEqual(enc("utf16", "😀"), .success([0x3D, 0xD8, 0x00, 0xDE]))
        XCTAssertEqual(enc("utf16", "😀", be), .success([0xD8, 0x3D, 0xDE, 0x00]))
        XCTAssertEqual(enc("utf16", "U+00E9"), .success([0xE9, 0x00]))
    }

    // MARK: Dates and times

    func testDOSDateTime() {
        // 2023-06-15: (43 << 9) | (6 << 5) | 15 = 0x56CF
        XCTAssertEqual(dec("dosdate", [0xCF, 0x56]), .value("2023-06-15", width: 2))
        assertInvalid(dec("dosdate", [0x0F, 0x56]), contains: "month")  // month 0
        assertInvalid(dec("dosdate", [0xAF, 0x57]), contains: "month")  // month 13
        assertInvalid(dec("dosdate", [0xC0, 0x56]), contains: "day")    // day 0
        assertInvalid(dec("dosdate", [0x5E, 0x56]), contains: "day")    // 2023-02-30
        XCTAssertEqual(dec("dosdate", [0x5D, 0x50]), .value("2020-02-29", width: 2))
        // 13:45:30 = (13 << 11) | (45 << 5) | 15 = 0x6DAF
        XCTAssertEqual(dec("dostime", [0xAF, 0x6D]), .value("13:45:30", width: 2))
        assertInvalid(dec("dostime", [0x00, 0xC0]), contains: "hour")   // hour 24
        assertInvalid(dec("dostime", [0x80, 0x07]), contains: "minute") // minute 60
        assertInvalid(dec("dostime", [0x1E, 0x00]), contains: "second") // 60 s
        XCTAssertEqual(dec("dosdatetime", [0xAF, 0x6D, 0xCF, 0x56]), .value("2023-06-15 13:45:30", width: 4))
        XCTAssertEqual(enc("dosdatetime", "2023-06-15 13:45:30"), .success([0xAF, 0x6D, 0xCF, 0x56]))
        XCTAssertEqual(enc("dosdate", "1980-01-01"), .success([0x21, 0x00]))
        assertFails(enc("dostime", "13:45:31"))    // odd seconds
        assertFails(enc("dosdate", "1979-12-31"))
        assertFails(enc("dosdate", "2023-13-01"))
        assertFails(enc("dosdatetime", "2023-06-15 13:45:30 UTC"))  // no zone for DOS
    }

    func testUnixTime() {
        XCTAssertEqual(dec("unixtime32", [0, 0, 0, 0]), .value("1970-01-01 00:00:00 UTC", width: 4))
        XCTAssertEqual(dec("unixtime32", [0xFF, 0xFF, 0xFF, 0x7F]), .value("2038-01-19 03:14:07 UTC", width: 4))
        XCTAssertEqual(dec("unixtime32", [0x00, 0x00, 0x00, 0x80]), .value("1901-12-13 20:45:52 UTC", width: 4))
        XCTAssertEqual(dec("unixtime32", [0xFF, 0xFF, 0xFF, 0xFF]), .value("1969-12-31 23:59:59 UTC", width: 4))
        XCTAssertEqual(dec("unixtime64", [0x00, 0xE1, 0x0B, 0x5E, 0, 0, 0, 0]), .value("2020-01-01 00:00:00 UTC", width: 8))
        assertInvalid(dec("unixtime64", [UInt8](repeating: 0x7F, count: 8)), contains: "range")
        XCTAssertEqual(enc("unixtime32", "1970-01-01 00:00:00"), .success([0, 0, 0, 0]))
        XCTAssertEqual(enc("unixtime32", "2020-01-01 00:00:00 UTC"), .success([0x00, 0xE1, 0x0B, 0x5E]))
        assertFails(enc("unixtime32", "2038-01-19 03:14:08"))
        assertFails(enc("unixtime32", "2020-01-01 24:00:00"))
        assertFails(enc("unixtime32", "2020-01-01"))
        assertFails(enc("unixtime32", "2020-01-01 00:00:00.5"))
        XCTAssertEqual(enc("unixtime64", "0001-01-01 00:00:00"),
                       .success(InspectorUtil.bytes(of: UInt64(bitPattern: -62_135_596_800), width: 8, .little)))
    }

    func testFileTime() {
        // 2020-01-01 00:00:00 UTC = 132223104000000000 = 0x01D5C03669050000
        let b = InspectorUtil.bytes(of: 0x01D5_C036_6905_0000, width: 8, .little)
        XCTAssertEqual(dec("filetime", b), .value("2020-01-01 00:00:00 UTC", width: 8))
        XCTAssertEqual(dec("filetime", [0, 0, 0, 0, 0, 0, 0, 0]), .value("1601-01-01 00:00:00 UTC", width: 8))
        let frac = InspectorUtil.bytes(of: 0x01D5_C036_6905_0000 + 1_234_567, width: 8, .little)
        XCTAssertEqual(dec("filetime", frac), .value("2020-01-01 00:00:00.1234567 UTC", width: 8))
        assertInvalid(dec("filetime", [UInt8](repeating: 0xFF, count: 8)), contains: "range")
        XCTAssertEqual(enc("filetime", "2020-01-01 00:00:00"), .success(b))
        XCTAssertEqual(enc("filetime", "2020-01-01 00:00:00.1234567 UTC"), .success(frac))
        XCTAssertEqual(enc("filetime", "2020-01-01T00:00:00.5Z"),
                       .success(InspectorUtil.bytes(of: 0x01D5_C036_6905_0000 + 5_000_000, width: 8, .little)))
        assertFails(enc("filetime", "1600-12-31 23:59:59"))
        assertFails(enc("filetime", "2020-01-01 00:00:00.12345678"))
    }

    func testOLEDate() {
        func ole(_ d: Double) -> DecodeResult { dec("oledate", InspectorUtil.bytes(of: d.bitPattern, width: 8, .little)) }
        XCTAssertEqual(ole(0), .value("1899-12-30 00:00:00", width: 8))
        XCTAssertEqual(ole(1.5), .value("1899-12-31 12:00:00", width: 8))
        XCTAssertEqual(ole(-1.25), .value("1899-12-29 06:00:00", width: 8))  // negative-fraction quirk
        XCTAssertEqual(ole(-0.5), .value("1899-12-30 12:00:00", width: 8))
        XCTAssertEqual(ole(43831.75), .value("2020-01-01 18:00:00", width: 8))
        XCTAssertEqual(ole(2.0 + 1.0 / 86_400_000 * 500), .value("1900-01-01 00:00:00.500", width: 8))
        assertInvalid(ole(.nan), contains: "finite")
        assertInvalid(ole(3_000_000), contains: "range")
    }

    // MARK: GUID

    func testGUID() {
        let bytes: [UInt8] = [0x33, 0x22, 0x11, 0x00, 0x55, 0x44, 0x77, 0x66, 0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
        let text = "{00112233-4455-6677-8899-AABBCCDDEEFF}"
        XCTAssertEqual(dec("guid", bytes, le), .value(text, width: 16))
        XCTAssertEqual(dec("guid", bytes, be), .value(text, width: 16))  // ignores LE/BE
        XCTAssertEqual(enc("guid", text), .success(bytes))
        XCTAssertEqual(enc("guid", text, be), .success(bytes))
        XCTAssertEqual(enc("guid", "00112233-4455-6677-8899-aabbccddeeff"), .success(bytes))
        XCTAssertEqual(enc("guid", "00112233445566778899AABBCCDDEEFF"), .success(bytes))
        assertFails(enc("guid", "{0011223-34455-6677-8899-AABBCCDDEEFF}"))
        assertFails(enc("guid", "{00112233-4455-6677-8899-AABBCCDDEEFG}"))
        assertFails(enc("guid", "{00112233-4455-6677-8899-AABBCCDDEE}"))
    }

    // MARK: Round trips

    /// For every editable built-in: decode sample bytes, feed the text back, expect the same bytes.
    func testRoundTripEveryEditableConverter() {
        let samples: [String: [[UInt8]]] = [
            "binary": [[0x00], [0xA5], [0xFF]],
            "int8": [[0x00], [0x7F], [0x80], [0xFF]],
            "uint8": [[0x00], [0xFF]],
            "int16": [[0x34, 0x12], [0x00, 0x80], [0xFF, 0xFF]],
            "uint16": [[0x34, 0x12], [0xFF, 0xFF]],
            "int24": [[0x00, 0x00, 0x80], [0x56, 0x34, 0x12], [0xFF, 0xFF, 0xFF]],
            "uint24": [[0x00, 0x00, 0x80], [0xFF, 0xFF, 0xFF]],
            "int32": [[0x78, 0x56, 0x34, 0x12], [0, 0, 0, 0x80]],
            "uint32": [[0x78, 0x56, 0x34, 0x12], [0xFF, 0xFF, 0xFF, 0xFF]],
            "int64": [[1, 2, 3, 4, 5, 6, 7, 0x88], [0, 0, 0, 0, 0, 0, 0, 0x80]],
            "uint64": [[1, 2, 3, 4, 5, 6, 7, 0x88], [UInt8](repeating: 0xFF, count: 8)],
            "sleb128": [[0x7F], [0x80, 0x7F], [0xC0, 0xBB, 0x78], [0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x7F]],
            "uleb128": [[0x00], [0xE5, 0x8E, 0x26], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01]],
            "float32": [[0xDB, 0x0F, 0x49, 0x40], [0, 0, 0xC0, 0x7F], [1, 0, 0x80, 0x7F], [0x12, 0x34, 0xC5, 0xFF],
                        [0, 0, 0x80, 0x7F], [0, 0, 0x80, 0xFF], [0, 0, 0, 0x80], [0, 0, 0, 0], [1, 0, 0, 0]],
            "float64": [[0x9A, 0x99, 0x99, 0x99, 0x99, 0x99, 0xB9, 0x3F], [1, 0, 0, 0, 0, 0, 0xF0, 0x7F],
                        [0, 0, 0, 0, 0, 0, 0, 0x80], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xEF, 0x7F]],
            "char": [[0x41], [0x0A], [0x5C], [0x80], [0xFF], [0x81]],
            "utf8": [[0x41], [0x0A], [0xC3, 0xA9], [0xE2, 0x82, 0xAC], [0xF0, 0x9F, 0x98, 0x80]],
            "utf16": [[0x41, 0x00], [0x3D, 0xD8, 0x00, 0xDE], [0xAC, 0x20]],
            "dosdate": [[0xCF, 0x56], [0x21, 0x00]],
            "dostime": [[0xAF, 0x6D], [0x00, 0x00]],
            "dosdatetime": [[0xAF, 0x6D, 0xCF, 0x56]],
            "unixtime32": [[0, 0, 0, 0], [0xFF, 0xFF, 0xFF, 0x7F], [0, 0, 0, 0x80]],
            "unixtime64": [[0x00, 0xE1, 0x0B, 0x5E, 0, 0, 0, 0], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]],
            "filetime": [[0, 0, 5, 0x69, 0x36, 0xC0, 0xD5, 0x01], [0x87, 0xD6, 0x17, 0x69, 0x36, 0xC0, 0xD5, 0x01]],
            "guid": [[0x33, 0x22, 0x11, 0x00, 0x55, 0x44, 0x77, 0x66, 0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]],
        ]
        let editable = ConverterRegistry.builtIns.filter(\.isEditable)
        XCTAssertEqual(Set(editable.map(\.identifier)), Set(samples.keys), "every editable converter needs samples")
        let optionSets = [InspectorOptions(byteOrder: .little), InspectorOptions(byteOrder: .big),
                          InspectorOptions(byteOrder: .little, integersAsHex: true),
                          InspectorOptions(byteOrder: .big, integersAsHex: true)]
        var checked = 0
        for c in editable {
            for o in optionSets {
                for bytes in samples[c.identifier] ?? [] {
                    // Some samples are invalid in the other byte order; those are skipped.
                    guard case let .value(text, width) = c.decode(bytes, options: o) else { continue }
                    checked += 1
                    let r = c.encode(text, available: bytes, options: o)
                    XCTAssertEqual(r, .success(Array(bytes[0..<width])), "\(c.identifier) \(o) “\(text)”")
                }
            }
        }
        XCTAssertGreaterThan(checked, 250)
    }

    // MARK: Code pages

    func testCodePageKnownPoints() {
        XCTAssertEqual(SingleByteCodePage.ebcdic037.decode(0xC1), "A")
        XCTAssertEqual(SingleByteCodePage.ebcdic037.decode(0x81), "a")
        XCTAssertEqual(SingleByteCodePage.ebcdic037.decode(0xF0), "0")
        XCTAssertEqual(SingleByteCodePage.ebcdic037.decode(0x40), " ")
        XCTAssertNil(SingleByteCodePage.ebcdic037.decode(0x25))  // LF control
        XCTAssertEqual(SingleByteCodePage.ebcdic037.encode("A"), 0xC1)
        XCTAssertEqual(SingleByteCodePage.cp437.decode(0x80), "Ç")
        XCTAssertEqual(SingleByteCodePage.cp437.decode(0xDB), "█")
        XCTAssertEqual(SingleByteCodePage.cp437.decode(0xFF), "\u{00A0}")
        XCTAssertNil(SingleByteCodePage.cp437.decode(0x01))
        XCTAssertEqual(SingleByteCodePage.cp437.encode("█"), 0xDB)
        XCTAssertEqual(SingleByteCodePage.macRoman.decode(0x80), "Ä")
        XCTAssertEqual(SingleByteCodePage.macRoman.decode(0xA5), "•")
        XCTAssertEqual(SingleByteCodePage.macRoman.encode("•"), 0xA5)
        XCTAssertEqual(SingleByteCodePage.windows1252.decode(0x80), "€")
        for b: UInt8 in [0x81, 0x8D, 0x8F, 0x90, 0x9D] { XCTAssertNil(SingleByteCodePage.windows1252.decode(b)) }
        XCTAssertNil(SingleByteCodePage.windows1252.encode("\u{81}"))
        XCTAssertEqual(SingleByteCodePage.windows1252.decode(0xE9), "é")
        XCTAssertEqual(SingleByteCodePage.ascii.decode(0x41), "A")
        XCTAssertNil(SingleByteCodePage.ascii.decode(0x7F))
        XCTAssertNil(SingleByteCodePage.ascii.decode(0x1F))
        XCTAssertNil(SingleByteCodePage.ascii.decode(0x80))
        XCTAssertNil(SingleByteCodePage.ascii.encode("é"))
        XCTAssertEqual(SingleByteCodePage.ascii.encode("\n"), 0x0A)
        for cp in SingleByteCodePage.allCases {
            XCTAssertFalse(cp.displayName.isEmpty)
            XCTAssertNil(cp.decode(0x00), "\(cp)")
            // Every printable byte round-trips through encode.
            for b in 0...255 {
                if let c = cp.decode(UInt8(b)) { XCTAssertEqual(cp.encode(c), UInt8(b), "\(cp) 0x\(String(b, radix: 16))") }
            }
        }
    }

    func testCodePageTablesAreComplete() {
        for t in [CodePageTables.cp437, CodePageTables.macRoman, CodePageTables.ebcdic037, CodePageTables.windows1252] {
            XCTAssertEqual(t.count, 256)
        }
        // CP437 and MacRoman and EBCDIC 037 are bijective onto 256 distinct scalars.
        for t in [CodePageTables.cp437, CodePageTables.macRoman, CodePageTables.ebcdic037] {
            XCTAssertEqual(Set(t).count, 256)
        }
    }

    // MARK: x86 preview

    func testX86BasicDecoder() {
        let d = BasicX86Decoder()
        func t(_ b: [UInt8], _ m: X86Mode) -> String? { d.decodeOne(b, mode: m)?.text }
        XCTAssertEqual(t([0x90], .bits64), "nop")
        XCTAssertEqual(t([0xC3, 0x90], .bits32), "ret")
        XCTAssertEqual(d.decodeOne([0xC3, 0x90], mode: .bits32)?.length, 1)
        XCTAssertEqual(t([0xCC], .bits16), "int3")
        XCTAssertEqual(t([0xCD, 0x80], .bits32), "int 0x80")
        XCTAssertEqual(t([0x55], .bits64), "push rbp")
        XCTAssertEqual(t([0x55], .bits32), "push ebp")
        XCTAssertEqual(t([0x41, 0x57], .bits64), "push r15")
        XCTAssertEqual(t([0x5D], .bits64), "pop rbp")
        XCTAssertEqual(t([0xB8, 0x01, 0x00, 0x00, 0x00], .bits32), "mov eax, 0x1")
        XCTAssertEqual(t([0xB8, 0x34, 0x12], .bits16), "mov ax, 0x1234")
        XCTAssertEqual(t([0x48, 0xB8, 1, 2, 3, 4, 5, 6, 7, 8], .bits64), "mov rax, 0x807060504030201")
        XCTAssertEqual(d.decodeOne([0x48, 0xB8, 1, 2, 3, 4, 5, 6, 7, 8], mode: .bits64)?.length, 10)
        XCTAssertEqual(t([0xB4, 0x09], .bits16), "mov ah, 0x9")
        XCTAssertEqual(t([0x40, 0xB4, 0x09], .bits64), "mov spl, 0x9")
        XCTAssertEqual(t([0xEB, 0xFE], .bits32), "jmp short $+0x0")
        XCTAssertEqual(t([0xEB, 0x05], .bits32), "jmp short $+0x7")
        XCTAssertEqual(t([0x74, 0xF0], .bits64), "je short $-0xe")
        XCTAssertEqual(t([0xE8, 0x00, 0x00, 0x00, 0x00], .bits64), "call $+0x5")
        XCTAssertEqual(t([0xE9, 0xFB, 0xFF, 0xFF, 0xFF], .bits32), "jmp $+0x0")
        XCTAssertEqual(t([0x0F, 0x85, 0x10, 0x00, 0x00, 0x00], .bits32), "jne $+0x16")
        XCTAssertEqual(t([0x40], .bits32), "inc eax")
        XCTAssertEqual(d.decodeOne([0x55], mode: .bits64)?.bytes, [0x55])
        XCTAssertNil(t([0x89, 0xE5], .bits64))          // ModRM: unsupported
        XCTAssertNil(t([0xB8, 0x01], .bits32))          // truncated
        XCTAssertNil(t([0x48], .bits64))                // lone REX
        XCTAssertNil(t([], .bits64))
    }

    /// Golden values taken from HxD 2.5 (user screenshot) for bytes 30 00 00 00 04 FC 00 00 ...
    func testDisassemblyMatchesHxDReference() {
        let d = BasicX86Decoder()
        let b: [UInt8] = [0x30, 0x00, 0x00, 0x00, 0x04, 0xFC]
        XCTAssertEqual(d.decodeOne(b, mode: .bits16)?.text, "xor [bx+si], al")
        XCTAssertEqual(d.decodeOne(b, mode: .bits32)?.text, "xor [eax], al")
        XCTAssertEqual(d.decodeOne(b, mode: .bits64)?.text, "xor [rax], al")
        XCTAssertEqual(d.decodeOne(b, mode: .bits64)?.length, 2)
        XCTAssertEqual(d.decodeOne([0x48, 0x01, 0xD8], mode: .bits64)?.text, "add rax, rbx")
        XCTAssertEqual(d.decodeOne([0x03, 0x44, 0x24, 0x08], mode: .bits32)?.text, "add eax, [esp+0x8]")
        XCTAssertEqual(d.decodeOne([0x3C, 0x7F], mode: .bits32)?.text, "cmp al, 0x7f")
    }
}
