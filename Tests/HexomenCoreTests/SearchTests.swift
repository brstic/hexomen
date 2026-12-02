import XCTest
@testable import HexomenCore

final class SearchTests: XCTestCase {

    func testMatchesAcrossReadWindowAndPieceBoundaries() throws {
        // A 64-byte read window; first match starts two bytes before the window boundary.
        var bytes = [UInt8](repeating: 0, count: 200)
        let needle: [UInt8] = [0xCA, 0xFE, 0xBA, 0xBE]
        bytes.replaceSubrange(62..<66, with: needle)
        let um = UndoManager(); um.groupsByEvent = false
        let m = ByteDocumentModel(baseline: MemoryByteSource(bytes), undoManager: um)
        // Second match crosses an edit-piece boundary: write half the needle as an edit.
        bytes.replaceSubrange(120..<124, with: needle)
        _ = try m.pasteWrite([0xCA, 0xFE], selection: ByteSelection(caret: 120), allowExtend: false)
        _ = try m.pasteWrite([0xBA, 0xBE], selection: ByteSelection(caret: 122), allowExtend: false)
        XCTAssertGreaterThan(m.table.pieceCount, 1)
        let n = SearchNeedle(bytes: needle)
        for chunk in [1, 3, 64, 1 << 20] {
            let all = try ByteSearcher.findAll(n, in: m.table, chunkSize: chunk).hits.map(\.offset)
            XCTAssertEqual(all, [62, 120], "chunk \(chunk)")
            let last = try ByteSearcher.findPrevious(n, in: m.table, from: m.length, chunkSize: chunk)
            XCTAssertEqual(last?.offset, 120)
            let prev = try ByteSearcher.findPrevious(n, in: m.table, from: 119, chunkSize: chunk)
            XCTAssertEqual(prev?.offset, 62)
            XCTAssertNil(try ByteSearcher.findPrevious(n, in: m.table, from: 61, chunkSize: chunk))
            XCTAssertEqual(try ByteSearcher.findNext(n, in: m.table, from: 63, chunkSize: chunk)?.offset, 120)
        }
    }

    func testCancelledReplaceAllPreservesBytes() throws {
        let m = ByteDocumentModel(bytes: [UInt8](repeating: 0xAA, count: 10_000))
        let t = CancellationToken(); t.cancel()
        XCTAssertThrowsError(try m.replaceAll(SearchNeedle(bytes: [0xAA]), with: [0xBB], cancel: t, selection: ByteSelection(caret: 0)))
        XCTAssertEqual(try m.table.allBytes(), [UInt8](repeating: 0xAA, count: 10_000))
        XCTAssertFalse(m.isDirty)
    }

    func testReplaceAllNonOverlappingTerminates() throws {
        let um = UndoManager(); um.groupsByEvent = false
        let m = ByteDocumentModel(baseline: MemoryByteSource([0xAA, 0xAA, 0xAA]), undoManager: um)
        um.beginUndoGrouping()
        let n = try m.replaceAll(SearchNeedle(bytes: [0xAA, 0xAA]), with: [0xAA, 0xAA, 0xAA], selection: ByteSelection(caret: 0))
        um.endUndoGrouping()
        XCTAssertEqual(n, 1)
        XCTAssertEqual(m.length, 4)
        um.undo()
        XCTAssertEqual(m.length, 3)
        XCTAssertFalse(m.isDirty)
    }

    func testReplaceAllOneUndoUnitManyHits() throws {
        let um = UndoManager(); um.groupsByEvent = false
        let src = (0..<5000).map { UInt8($0 % 7) }
        let m = ByteDocumentModel(baseline: MemoryByteSource(src), undoManager: um)
        um.beginUndoGrouping()
        let n = try m.replaceAll(SearchNeedle(bytes: [3, 4]), with: [0xEE], selection: ByteSelection(caret: 0))
        um.endUndoGrouping()
        let expectedCount = (0..<4999).filter { src[$0] == 3 && src[$0 + 1] == 4 }.count
        XCTAssertEqual(n, expectedCount)
        XCTAssertEqual(m.length, Int64(5000 - expectedCount))
        XCTAssertTrue(try ByteSearcher.findAll(SearchNeedle(bytes: [3, 4]), in: m.table).hits.isEmpty)
        um.undo()
        XCTAssertEqual(try m.table.allBytes(), src)
    }

    func testStaleRevisionRejected() throws {
        let m = ByteDocumentModel(bytes: [1, 2, 3])
        let rev = m.revision
        _ = try m.typeByte(9, at: 0, mode: .overwrite, selection: ByteSelection(caret: 0))
        XCTAssertThrowsError(try m.replaceAll(SearchNeedle(bytes: [2]), with: [5], expectedRevision: rev, selection: ByteSelection(caret: 0))) {
            XCTAssertEqual($0 as? ReplaceError, .staleRevision)
        }
        XCTAssertThrowsError(try m.replaceOne(SearchNeedle(bytes: [1]), at: 0, with: [5], selection: ByteSelection(caret: 0)))
        XCTAssertEqual(try m.table.allBytes(), [9, 2, 3])
    }

    func testFixedSizeReplaceRejectsLengthChange() throws {
        let m = ByteDocumentModel(bytes: [1, 2, 1, 2])
        m.isFixedSize = true
        XCTAssertThrowsError(try m.replaceAll(SearchNeedle(bytes: [1]), with: [7, 7], selection: ByteSelection(caret: 0)))
        XCTAssertEqual(try m.replaceAll(SearchNeedle(bytes: [1]), with: [7], selection: ByteSelection(caret: 0)), 2)
        XCTAssertEqual(try m.table.allBytes(), [7, 2, 7, 2])
    }

    func testNeedleBuilders() throws {
        XCTAssertEqual(try NeedleBuilder.text("Ab", encoding: .codePage(.ascii), matchCase: true).get().bytes, [0x41, 0x62])
        let ci = try NeedleBuilder.text("Ab", encoding: .codePage(.ascii), matchCase: false).get()
        XCTAssertEqual(ci.alternates, [0x61, 0x42])
        XCTAssertEqual(try NeedleBuilder.text("é", encoding: .utf8, matchCase: true).get().bytes, [0xC3, 0xA9])
        XCTAssertEqual(try NeedleBuilder.text("A€", encoding: .utf16LE, matchCase: true).get().bytes, [0x41, 0x00, 0xAC, 0x20])
        XCTAssertEqual(try NeedleBuilder.text("A", encoding: .utf16BE, matchCase: false).get().alternates, [0x00, 0x61])
        XCTAssertEqual(NeedleBuilder.text("", encoding: .utf8, matchCase: true), .failure(.empty))
        if case .failure(.unrepresentable) = NeedleBuilder.text("€", encoding: .codePage(.ascii), matchCase: true) {} else { XCTFail() }
        XCTAssertEqual(try NeedleBuilder.integer("4660", width: .w16, signed: false, bigEndian: false).get().bytes, [0x34, 0x12])
        XCTAssertEqual(try NeedleBuilder.integer("0x1234", width: .w16, signed: false, bigEndian: true).get().bytes, [0x12, 0x34])
        XCTAssertEqual(try NeedleBuilder.integer("-1", width: .w32, signed: true, bigEndian: false).get().bytes, [0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertEqual(try NeedleBuilder.integer("-8388608", width: .w32, signed: true, bigEndian: false).get().bytes, [0x00, 0x00, 0x80, 0xFF])
        if case .failure = NeedleBuilder.integer("256", width: .w8, signed: false, bigEndian: false) {} else { XCTFail() }
        if case .failure = NeedleBuilder.integer("128", width: .w8, signed: true, bigEndian: false) {} else { XCTFail() }
        if case .failure = NeedleBuilder.integer("-1", width: .w8, signed: false, bigEndian: false) {} else { XCTFail() }
        XCTAssertEqual(try NeedleBuilder.float("1.0", double: false, bigEndian: false).get().bytes, [0, 0, 0x80, 0x3F])
        XCTAssertEqual(try NeedleBuilder.float("-0", double: false, bigEndian: true).get().bytes, [0x80, 0, 0, 0])
        XCTAssertEqual(try NeedleBuilder.float("1.0", double: true, bigEndian: true).get().bytes, [0x3F, 0xF0, 0, 0, 0, 0, 0, 0])
        if case .failure = NeedleBuilder.float("1e40", double: false, bigEndian: false) {} else { XCTFail() }
        XCTAssertEqual(try NeedleBuilder.hex("de ad BE ef").get().bytes, [0xDE, 0xAD, 0xBE, 0xEF])
    }

    func testCaseInsensitiveSearchFinds() throws {
        let data = Array("xxHeLLo world hello".utf8)
        let n = try NeedleBuilder.text("hello", encoding: .codePage(.ascii), matchCase: false).get()
        XCTAssertEqual(try ByteSearcher.findAll(n, in: MemoryReader(data)).hits.map(\.offset), [2, 14])
        let exact = try NeedleBuilder.text("hello", encoding: .codePage(.ascii), matchCase: true).get()
        XCTAssertEqual(try ByteSearcher.findAll(exact, in: MemoryReader(data)).hits.map(\.offset), [14])
    }

    func testSearchWithinRangesNeverCrossesHoles() throws {
        // Two segments concatenated; a needle spanning the join must not match when ranges are given.
        let data: [UInt8] = [1, 2, 3, 4, 5, 6]
        let n = SearchNeedle(bytes: [3, 4])
        XCTAssertEqual(try ByteSearcher.findAll(n, in: MemoryReader(data)).hits.count, 1)
        XCTAssertEqual(try ByteSearcher.findAll(n, in: MemoryReader(data), ranges: [0..<3, 3..<6]).hits.count, 0)
    }

    func testFindAllOverlapping() throws {
        let hits = try ByteSearcher.findAll(SearchNeedle(bytes: [0xAA, 0xAA]), in: MemoryReader([0xAA, 0xAA, 0xAA])).hits
        XCTAssertEqual(hits.map(\.offset), [0, 1])
        XCTAssertEqual(try ByteSearcher.findNonOverlapping(SearchNeedle(bytes: [0xAA, 0xAA]), in: MemoryReader([0xAA, 0xAA, 0xAA])).map(\.offset), [0])
    }
}
