import XCTest
@testable import HexomenCore

final class SmartCompareTests: XCTestCase {
    func random(_ n: Int, seed: UInt64 = 7) -> [UInt8] {
        var s = seed
        return (0..<n).map { _ in s = s &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: s >> 33) }
    }

    func smart(_ a: [UInt8], _ b: [UInt8], chunk: Int = 1 << 20) throws -> [DiffRange] {
        try SmartCompare.compare(MemoryReader(a), MemoryReader(b), lookahead: SmartCompare.defaultLookahead, anchor: SmartCompare.defaultAnchor,
                                 cancel: nil, progress: nil, limit: 1_000_000, chunkSize: chunk).ranges
    }

    func testIdentical() throws {
        let a = random(200_000)
        XCTAssertEqual(try smart(a, a), [])
    }

    func testInsertionIsOneRangeNotEverythingAfter() throws {
        let a = random(1 << 20)
        var b = a
        b.insert(contentsOf: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10], at: 0x5000)
        let d = try smart(a, b)
        XCTAssertEqual(d, [DiffRange(leftOffset: 0x5000, leftLength: 0, rightOffset: 0x5000, rightLength: 10)])
        XCTAssertEqual(d[0].kind, .inserted)
        // Positional compare reports everything after the insertion as different.
        XCTAssertGreaterThan(try PositionalCompare.compare(MemoryReader(a), MemoryReader(b)).ranges.count, 1000)
    }

    func testDeletion() throws {
        let a = random(300_000)
        var b = a
        b.removeSubrange(1000..<1300)
        let d = try smart(a, b)
        XCTAssertEqual(d, [DiffRange(leftOffset: 1000, leftLength: 300, rightOffset: 1000, rightLength: 0)])
        XCTAssertEqual(d[0].kind, .deleted)
    }

    func testSubstitutionsAndCalibrationFiles() throws {
        let a = random(1 << 20)
        var b = a
        for o in [0x120, 0x121, 0xFFF00] { b[o] ^= 0xFF }
        let d = try smart(a, b)
        XCTAssertEqual(d.map(\.leftOffset), [0x120, 0xFFF00])
        XCTAssertEqual(d.map(\.leftLength), [2, 1])
        XCTAssertEqual(d.map(\.kind), [.changed, .changed])
    }

    func testMixedEditsAndChunkIndependence() throws {
        let a = random(400_000, seed: 3)
        var b = a
        b.replaceSubrange(50_000..<50_004, with: [0xAA, 0xBB, 0xCC, 0xDD])    // changed 4
        b.insert(contentsOf: Array(repeating: 0xEE, count: 37), at: 120_000) // inserted 37
        b.removeSubrange(300_000..<300_500)                                 // deleted 500
        for chunk in [97, 4096, 1 << 20] {
            let d = try smart(a, b, chunk: chunk)
            XCTAssertEqual(d.map(\.kind), [.changed, .inserted, .deleted], "chunk \(chunk)")
            XCTAssertEqual(d[0], DiffRange(leftOffset: 50_000, leftLength: 4, rightOffset: 50_000, rightLength: 4))
            XCTAssertEqual(d[1], DiffRange(leftOffset: 120_000, leftLength: 0, rightOffset: 120_000, rightLength: 37))
            XCTAssertEqual(d[2].leftLength, 500)
            XCTAssertEqual(d[2].rightLength, 0)
            let s = DiffSummary(d)
            XCTAssertEqual(s.changedBytes, 4); XCTAssertEqual(s.insertedBytes, 37); XCTAssertEqual(s.deletedBytes, 500)
        }
    }

    func testTailsAndEmptyFiles() throws {
        let a = random(5000)
        XCTAssertEqual(try smart(a, a + [1, 2, 3]), [DiffRange(leftOffset: 5000, leftLength: 0, rightOffset: 5000, rightLength: 3)])
        XCTAssertEqual(try smart(a + [9], a), [DiffRange(leftOffset: 5000, leftLength: 1, rightOffset: 5000, rightLength: 0)])
        XCTAssertEqual(try smart([], [1, 2]), [DiffRange(leftOffset: 0, leftLength: 0, rightOffset: 0, rightLength: 2)])
        XCTAssertEqual(try smart([], []), [])
    }

    func testUnrelatedFilesStayBoundedAndCoverEverything() throws {
        let a = random(300_000, seed: 1), b = random(300_000, seed: 2)
        let d = try smart(a, b)
        XCTAssertFalse(d.isEmpty)
        XCTAssertEqual(d.reduce(0) { $0 + $1.leftLength }, 300_000)
        XCTAssertEqual(d.reduce(0) { $0 + $1.rightLength }, 300_000)
    }

    func testOffsetMapping() throws {
        let d = [DiffRange(leftOffset: 100, leftLength: 0, rightOffset: 100, rightLength: 10),
                 DiffRange(leftOffset: 500, leftLength: 20, rightOffset: 510, rightLength: 0)]
        XCTAssertEqual(d.mapLeftToRight(50), 50)
        XCTAssertEqual(d.mapLeftToRight(100), 110)
        XCTAssertEqual(d.mapLeftToRight(200), 210)
        XCTAssertEqual(d.mapLeftToRight(510), 510) // inside the deleted block
        XCTAssertEqual(d.mapLeftToRight(600), 590)
        XCTAssertEqual(d.mapRightToLeft(590), 600)
        XCTAssertEqual(d.mapRightToLeft(105), 100) // inside the inserted block
    }

    func testCancellation() {
        let t = CancellationToken(); t.cancel()
        XCTAssertThrowsError(try SmartCompare.compare(MemoryReader(random(1000)), MemoryReader(random(1000, seed: 9)), cancel: t))
    }
}
