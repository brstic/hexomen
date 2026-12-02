import XCTest
@testable import HexomenCore

final class ExportTests: XCTestCase {
    let data = MemoryReader([0x00, 0x7F, 0x80, 0xFF])

    func testCodeExportGoldens() throws {
        let o = CodeExportOptions(bytesPerLine: 2, uppercaseHex: true, arrayName: "data")
        XCTAssertEqual(try CodeExport.render(reader: data, language: .c, options: o),
                       "unsigned char data[4] = {\n    0x00, 0x7F,\n    0x80, 0xFF\n};\n")
        XCTAssertEqual(try CodeExport.render(reader: data, language: .csharp, options: o),
                       "byte[] data = {\n    0x00, 0x7F,\n    0x80, 0xFF\n};\n")
        XCTAssertEqual(try CodeExport.render(reader: data, language: .java, options: o),
                       "byte[] data = {\n    0x00, 0x7F,\n    (byte) 0x80, (byte) 0xFF\n};\n")
        XCTAssertEqual(try CodeExport.render(reader: data, language: .pascal, options: o),
                       "data: array[0..3] of Byte = (\n    $00, $7F,\n    $80, $FF\n);\n")
        XCTAssertEqual(try CodeExport.render(reader: data, language: .vbnet, options: o),
                       "Dim data As Byte() = { _\n    &H00, &H7F, _\n    &H80, &HFF _\n}\n")
        XCTAssertEqual(try CodeExport.render(reader: data, language: .purebasic, options: o),
                       "DataSection\n  data:\n  Data.a $00, $7F\n  Data.a $80, $FF\nEndDataSection\n")
    }

    func testCodeExportEmptyAndIdentifiers() throws {
        XCTAssertEqual(try CodeExport.render(reader: MemoryReader([]), language: .c), "unsigned char data[0] = {\n};\n")
        XCTAssertEqual(CodeExport.sanitizeIdentifier("1 my-array", language: .c), "_1_my_array")
        XCTAssertEqual(CodeExport.sanitizeIdentifier("int", language: .c), "int_")
        XCTAssertEqual(CodeExport.sanitizeIdentifier("9x", language: .pascal), "a_9x")
    }

    func testPasteboardLimit() {
        let big = SliceReader(PieceTable(source: MemoryByteSource([0])), 0..<1) // tiny reader…
        XCTAssertNoThrow(try CodeExport.render(reader: big, language: .c))
        XCTAssertThrowsError(try ExportLimits.checkPasteboard(predictedSize: ExportLimits.maxBytesForPasteboard + 1))
        XCTAssertGreaterThan(CodeExport.predictedSize(byteCount: 4 << 20, language: .c), ExportLimits.maxBytesForPasteboard)
    }

    func testFormattedPlainTextPadsLastRow() throws {
        var o = DumpOptions(); o.bytesPerRow = 4
        let text = try FormattedExport.render(reader: MemoryReader([0x41, 0x42, 0x00, 0x43, 0x44]), format: .plainText, options: o)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(lines[0], "Offset(h) 00 01 02 03  Decoded text")
        XCTAssertEqual(lines[1], "00000000  41 42 00 43  AB.C")
        XCTAssertEqual(lines[2], "00000004  44           D")
    }

    func testEscaping() {
        XCTAssertEqual(FormattedExport.escapeHTML("<a&\"b\">"), "&lt;a&amp;&quot;b&quot;&gt;")
        XCTAssertEqual(FormattedExport.escapeRTF("{\\}é"), "\\{\\\\\\}\\u233?")
        XCTAssertEqual(FormattedExport.escapeTeX("#$%&_{}~^\\"), "\\#\\$\\%\\&\\_\\{\\}\\textasciitilde{}\\textasciicircum{}\\textbackslash{}")
    }

    func testHTMLDumpEscapesDecodedText() throws {
        var o = DumpOptions(); o.bytesPerRow = 4
        let html = try FormattedExport.render(reader: MemoryReader(Array("<&>".utf8)), format: .html, options: o)
        XCTAssertTrue(html.contains("&lt;&amp;&gt;"))
        XCTAssertTrue(html.hasPrefix("<!DOCTYPE html>"))
        let rtf = try FormattedExport.render(reader: MemoryReader([0x7B]), format: .rtf, options: o)
        XCTAssertTrue(rtf.hasPrefix("{\\rtf1"))
        XCTAssertTrue(rtf.contains("\\{"))
    }

    func testCopyFormats() {
        XCTAssertEqual(CopyFormats.hexString(bytes: [0xDE, 0xAD]), "DE AD")
        XCTAssertEqual(CopyFormats.offset(0x25F, radix: .hex, minimumDigits: 8), "0000025F")
    }

    // MARK: Split / Join

    func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("hexomen-split-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func testSplitJoinRoundTrip() throws {
        let dir = tempDir()
        let bytes = (0..<1_000_000).map { _ in UInt8.random(in: 0...255) }
        let plan = try SplitPlan.make(totalSize: Int64(bytes.count), partSize: 100_000, outputDirectory: dir, baseName: "img.bin")
        XCTAssertEqual(plan.outputs.count, 10)
        XCTAssertEqual(plan.outputs.first?.lastPathComponent, "img.bin.001")
        try plan.execute(reader: MemoryReader(bytes))
        let uneven = try SplitPlan.make(totalSize: Int64(bytes.count), partSize: 99_999, outputDirectory: dir, baseName: "u.bin")
        XCTAssertEqual(uneven.outputs.count, 11)
        try uneven.execute(reader: MemoryReader(bytes))
        let out = dir.appendingPathComponent("joined.bin")
        let jp = try JoinPlan.make(inputs: uneven.outputs, output: out)
        XCTAssertEqual(jp.totalSize, Int64(bytes.count))
        try jp.execute()
        XCTAssertEqual([UInt8](try Data(contentsOf: out)), bytes)
    }

    func testSplitRefusesCollisionsAndKeepsExisting() throws {
        let dir = tempDir()
        let existing = dir.appendingPathComponent("x.002")
        try Data([42]).write(to: existing)
        XCTAssertThrowsError(try SplitPlan.make(totalSize: 10, partSize: 4, outputDirectory: dir, baseName: "x"))
        XCTAssertEqual(try Data(contentsOf: existing), Data([42]))
        XCTAssertThrowsError(try SplitPlan.make(totalSize: 10, partSize: 0, outputDirectory: dir, baseName: "y"))
    }

    func testJoinRefusesOutputAsInput() throws {
        let dir = tempDir()
        let a = dir.appendingPathComponent("a"), b = dir.appendingPathComponent("b")
        try Data([1]).write(to: a); try Data([2]).write(to: b)
        XCTAssertThrowsError(try JoinPlan.make(inputs: [a, b], output: a))
        let alias = dir.appendingPathComponent("alias")
        try FileManager.default.linkItem(at: b, to: alias)
        XCTAssertThrowsError(try JoinPlan.make(inputs: [a, b], output: alias)) // same inode via hard link
    }

    func testCancelledSplitLeavesNoTemporaries() throws {
        let dir = tempDir()
        let plan = try SplitPlan.make(totalSize: 3_000_000, partSize: 1_000_000, outputDirectory: dir, baseName: "c")
        let t = CancellationToken(); t.cancel()
        XCTAssertThrowsError(try plan.execute(reader: MemoryReader([UInt8](repeating: 1, count: 3_000_000)), cancel: t))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }
}
