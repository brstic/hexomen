import XCTest
@testable import HexomenCore

final class SizeParserTests: XCTestCase {
    func p(_ s: String, _ u: SizeUnit = .bytes, _ r: NumberParser.Radix = .decimal) -> Int64? { try? SizeParser.parse(s, defaultUnit: u, radix: r).get() }

    func testUnitsAndSuffixes() {
        XCTAssertEqual(p("512"), 512)
        XCTAssertEqual(p("512", .kb), 524_288)
        XCTAssertEqual(p("512k"), 524_288)
        XCTAssertEqual(p("512 KB"), 524_288)
        XCTAssertEqual(p("512KiB"), 524_288)
        XCTAssertEqual(p("1.5 MB"), 1_572_864)
        XCTAssertEqual(p("1.5", .mb), 1_572_864)
        XCTAssertEqual(p("2g"), 2_147_483_648)
        XCTAssertEqual(p("128 kb", .mb), 131_072)          // suffix wins over default unit
        XCTAssertEqual(p("100 bytes", .kb), 100)
        XCTAssertEqual(p("1,048,576"), 1_048_576)
    }

    func testRadixAndPrefixes() {
        XCTAssertEqual(p("0x80000"), 0x80000)
        XCTAssertEqual(p("0x80000", .kb), 0x80000 * 1024)    // explicit hex value in the chosen unit
        XCTAssertEqual(p("80000", .bytes, .hex), 0x80000)
        XCTAssertEqual(p("1B", .bytes, .hex), 0x1B)          // hex digits are not mistaken for units
        XCTAssertEqual(p("ff", .bytes, .hex), 255)
        XCTAssertEqual(p("200h"), 0x200)
    }

    func testRejections() {
        XCTAssertEqual(try? SizeParser.parse("", defaultUnit: .kb).get(), nil)
        XCTAssertEqual(SizeParser.parse("0.3 KB"), .failure(.notWholeBytes("0.3 KB")))
        if case .failure(.invalid) = SizeParser.parse("abc", defaultUnit: .kb) {} else { XCTFail() }
        if case .failure(.invalid) = SizeParser.parse("12 parsecs") {} else { XCTFail() }
        if case .failure(.tooLarge) = SizeParser.parse("99999999999 GB") {} else { XCTFail() }
    }

    func testFormatting() {
        XCTAssertEqual(SizeParser.human(524_288), "512 KB")
        XCTAssertEqual(SizeParser.human(1_572_864), "1.5 MB")
        XCTAssertEqual(SizeParser.human(300), "300 bytes")
        XCTAssertTrue(SizeParser.describe(524_288).hasPrefix("512 KB ("))
    }
}
