import XCTest
@testable import HexomenCore

final class FormatsTests: XCTestCase {
    let fixture = ":020000040001F9\n:02000000AABB99\n:01001000CC23\n:00000001FF\n"

    func testIntelHexAcceptanceFixture() throws {
        let img = try IntelHex.parse(fixture).image
        XCTAssertEqual(img.segments.count, 2)
        XCTAssertEqual(img.segments[0].address, 0x0001_0000)
        XCTAssertEqual(img.segments[0].bytes, [0xAA, 0xBB])
        XCTAssertEqual(img.segments[1].address, 0x0001_0010)
        XCTAssertEqual(img.segments[1].bytes, [0xCC])
        XCTAssertEqual(img.gaps, [0x10002..<0x10010])
        XCTAssertEqual(img.byte(at: 0x10001), 0xBB)
        XCTAssertNil(img.byte(at: 0x10005))
    }

    func testIntelHexRoundTripPreservesGap() throws {
        let img = try IntelHex.parse(fixture).image
        for v in [IntelHex.Variant.i32hex, .i16hex] {
            let text = try IntelHex.export(img, variant: v)
            let back = try IntelHex.parse(text).image
            XCTAssertEqual(back.segments, img.segments, "\(v)")
            XCTAssertEqual(back.gaps, img.gaps)
        }
        // 16-bit variant cannot address 0x10000.
        XCTAssertThrowsError(try IntelHex.export(img, variant: .i8hex))
    }

    func testIntelHexChecksumFailureNamesLine() {
        let bad = fixture.replacingOccurrences(of: ":02000000AABB99", with: ":02000000AABC99")
        XCTAssertThrowsError(try IntelHex.parse(bad)) { e in
            XCTAssertEqual((e as? FormatError)?.line, 2, "\(e)")
        }
    }

    func testIntelHexMalformedLines() {
        XCTAssertThrowsError(try IntelHex.parse("020000040001F9\n:00000001FF\n")) { XCTAssertEqual(($0 as? FormatError)?.line, 1) }
        XCTAssertThrowsError(try IntelHex.parse(":0200000004AABB99\n:00000001FF\n"))
        XCTAssertThrowsError(try IntelHex.parse(":02000000AABB99\n")) // missing EOF
        XCTAssertThrowsError(try IntelHex.parse(":00000001FF\n:02000000AABB99\n")) // data after EOF
    }

    func testIntelHexOutOfOrderAndConflicts() throws {
        // Out-of-order records produce sorted segments; identical overlaps coalesce.
        let ooo = ":01001000CC23\n:02000000AABB99\n:01000100BB43\n:00000001FF\n"
        let img = try IntelHex.parse(ooo).image
        XCTAssertEqual(img.segments.map(\.address), [0x0000, 0x0010])
        XCTAssertEqual(img.segments[0].bytes, [0xAA, 0xBB])
        // Conflicting byte at 0x0001 (BB vs CC) requires a decision.
        let conflict = ":02000000AABB99\n:01000100CC32\n:00000001FF\n"
        XCTAssertThrowsError(try IntelHex.parse(conflict)) { XCTAssertTrue($0 is AddressConflictError, "\($0)") }
        XCTAssertEqual(try IntelHex.parse(conflict, policy: .keepLast).image.segments[0].bytes, [0xAA, 0xCC])
        XCTAssertEqual(try IntelHex.parse(conflict, policy: .keepFirst).image.segments[0].bytes, [0xAA, 0xBB])
    }

    func testIntelHexStartAddressSeparateFromData() throws {
        let text = ":020000040001F9\n:02000000AABB99\n:04000005000123458E\n:00000001FF\n"
        let img = try IntelHex.parse(text).image
        XCTAssertEqual(img.startAddress, 0x0001_2345)
        XCTAssertEqual(img.lowestAddress, 0x0001_0000)
        let back = try IntelHex.parse(try IntelHex.export(img, variant: .i32hex)).image
        XCTAssertEqual(back.startAddress, 0x0001_2345)
    }

    func testSRecordRoundTripAllSizes() throws {
        let img = try IntelHex.parse(fixture).image
        for size in [SRecord.AddressSize.bits24, .bits32] {
            let text = try SRecord.export(img, addressSize: size)
            let back = try SRecord.parse(text).image
            XCTAssertEqual(back.segments, img.segments)
        }
        XCTAssertThrowsError(try SRecord.export(img, addressSize: .bits16))
        let small = AddressedImage(segments: [Segment(address: 0x100, bytes: [1, 2, 3])], startAddress: 0x100)
        let s1 = try SRecord.export(small, addressSize: .auto)
        XCTAssertTrue(s1.contains("S1"))
        XCTAssertTrue(s1.contains("S9"))
        XCTAssertEqual(try SRecord.parse(s1).image.startAddress, 0x100)
    }

    func testSRecordChecksumAndCount() throws {
        // Known-good record from the classic S-record example.
        let good = "S00F000068656C6C6F202020202000003C\nS11F00007C0802A6900100049421FFF07C6C1B787C8C23783C6000003863000026\nS5030001FB\nS9030000FC\n"
        let img = try SRecord.parse(good).image
        XCTAssertEqual(img.segments.first?.address, 0)
        XCTAssertEqual(img.segments.first?.bytes.count, 28)
        let badSum = good.replacingOccurrences(of: "3863000026", with: "3863000027")
        XCTAssertThrowsError(try SRecord.parse(badSum)) { XCTAssertEqual(($0 as? FormatError)?.line, 2) }
        let badCount = good.replacingOccurrences(of: "S5030001FB", with: "S5030002FA")
        XCTAssertThrowsError(try SRecord.parse(badCount))
    }

    func testFlattenPlan() throws {
        let img = try IntelHex.parse(fixture).image
        let plan = img.flattened(base: 0x10000, end: 0x10011, fill: 0xFF)
        XCTAssertEqual(plan.size, 0x11)
        let bytes = try img.flattenedBytes(plan)
        XCTAssertEqual(bytes.count, 0x11)
        XCTAssertEqual(Array(bytes[0..<3]), [0xAA, 0xBB, 0xFF])
        XCTAssertEqual(bytes[0x10], 0xCC)
    }

    func testETLIsReportedUnsupported() {
        XCTAssertFalse(ETLExtended.isSupported)
        XCTAssertFalse(ETLExtended.compatibilityNote.isEmpty)
    }

    // MARK: Segmented layout

    func testSegmentedLayoutFoldsGaps() {
        let segs = [SegmentedRowLayout.Seg(address: 0x10000, offset: 0, length: 2),
                    SegmentedRowLayout.Seg(address: 0x10010, offset: 2, length: 1)]
        let l = SegmentedRowLayout(segments: segs, bytesPerRow: 16)
        XCTAssertEqual(l.rowCount, 3) // data row, gap row, data row
        XCTAssertEqual(l.row(0).address, 0x10000)
        XCTAssertEqual(l.row(0).endColumn, 2)
        if case .gap(let g) = l.row(1).kind { XCTAssertEqual(g, 0x10002..<0x10010) } else { XCTFail() }
        XCTAssertEqual(l.row(2).address, 0x10010)
        XCTAssertEqual(l.row(2).offset(ofColumn: 0), 2)
        XCTAssertEqual(l.position(of: 2).row, 2)
        XCTAssertEqual(l.address(of: 2), 0x10010)
        XCTAssertEqual(l.dataRanges, [0..<2, 2..<3])
        // Unaligned segment start: leading empty cells.
        let u = SegmentedRowLayout(segments: [.init(address: 0x1005, offset: 0, length: 20)], bytesPerRow: 16)
        XCTAssertEqual(u.row(0).firstColumn, 5)
        XCTAssertEqual(u.row(0).offset(ofColumn: 5), 0)
        XCTAssertNil(u.row(0).offset(ofColumn: 4))
        XCTAssertEqual(u.position(of: 11).row, 1)
        XCTAssertEqual(u.position(of: 11).column, 0)
    }

    func testPlainLayoutEOFRowAndNoPhantomCells() {
        for (len, rows) in [(0, 1), (1, 1), (16, 2), (17, 2)] as [(Int64, Int64)] {
            let l = PlainRowLayout(length: len, bytesPerRow: 16)
            XCTAssertEqual(l.rowCount, rows, "len \(len)")
            XCTAssertEqual(l.position(of: len).row, rows - 1)
        }
        let l = PlainRowLayout(length: 17, bytesPerRow: 16)
        XCTAssertEqual(l.row(1).endColumn, 1)
        XCTAssertNil(l.row(1).offset(ofColumn: 1))
        XCTAssertEqual(l.nearestOffset(row: 1, column: 10), 17) // click past last byte = EOF
        let big = PlainRowLayout(length: 0x1_0000_1000, bytesPerRow: 16)
        XCTAssertEqual(big.position(of: 0x1_0000_0010).row, 0x1000_0001)
        XCTAssertEqual(big.row(0x1000_0001).offsetOfColumn0, 0x1_0000_0010)
    }

    func testMachOCoreSnapshotRegions() throws {
        let core = MemorySnapshot.makeSyntheticMachOCore(regions: [(0x1_0000_0000, [1, 2, 3, 4]), (0x1_0001_0000, [9, 8])])
        let (fmt, regions) = try MemorySnapshot.regions(of: MemoryReader(core))
        XCTAssertEqual(fmt, "Mach-O core")
        XCTAssertEqual(regions.map(\.address), [0x1_0000_0000, 0x1_0001_0000])
        XCTAssertEqual(regions.map(\.fileLength), [4, 2])
        XCTAssertEqual(try MemoryReader(core).bytes(regions[1].fileOffset..<(regions[1].fileOffset + 2)), [9, 8])
        XCTAssertThrowsError(try MemorySnapshot.regions(of: MemoryReader([UInt8](repeating: 0, count: 100))))
        var notCore = core; notCore[12] = 2 // MH_EXECUTE
        XCTAssertThrowsError(try MemorySnapshot.regions(of: MemoryReader(notCore)))
    }

    func testMarkSavedAsOlderRevisionKeepsDirty() throws {
        let m = ByteDocumentModel(bytes: [1, 2])
        let written = m.snapshot().table
        _ = try m.typeByte(9, at: 0, mode: .overwrite, selection: ByteSelection(caret: 0))
        m.markSaved(as: written)
        XCTAssertTrue(m.isDirty)
    }
}
