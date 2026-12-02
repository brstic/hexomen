import XCTest
@testable import HexomenCore

final class EngineTests: XCTestCase {

    func model(_ bytes: [UInt8]) -> (ByteDocumentModel, UndoManager) {
        let um = UndoManager()
        um.groupsByEvent = false
        let m = ByteDocumentModel(baseline: MemoryByteSource(bytes), undoManager: um)
        return (m, um)
    }

    func undoable(_ um: UndoManager, _ body: () throws -> Void) rethrows {
        um.beginUndoGrouping(); defer { um.endUndoGrouping() }
        try body()
    }

    func content(_ m: ByteDocumentModel) -> [UInt8] { try! m.table.allBytes() }

    // MARK: Acceptance fixtures (section 8)

    func testPasteInsertAndWriteAtCaret() throws {
        let (m, um) = model([0x00, 0x11, 0x22, 0x33])
        try undoable(um) { _ = try m.pasteInsert([0xAA, 0xBB], selection: ByteSelection(caret: 1)) }
        XCTAssertEqual(content(m), [0x00, 0xAA, 0xBB, 0x11, 0x22, 0x33])
        um.undo()
        XCTAssertEqual(content(m), [0x00, 0x11, 0x22, 0x33])
        XCTAssertFalse(m.isDirty)
        try undoable(um) { _ = try m.pasteWrite([0xAA, 0xBB], selection: ByteSelection(caret: 1), allowExtend: false) }
        XCTAssertEqual(content(m), [0x00, 0xAA, 0xBB, 0x33])
        um.undo()
        XCTAssertEqual(content(m), [0x00, 0x11, 0x22, 0x33])
    }

    func testPasteWithInclusiveSelectionAndFixedSize() throws {
        let (m, um) = model([0x00, 0x11, 0x22, 0x33])
        let sel = ByteSelection(range: 1..<3) // inclusive 1…2
        try undoable(um) { _ = try m.pasteInsert([0xAA], selection: sel) }
        XCTAssertEqual(content(m), [0x00, 0xAA, 0x33])
        um.undo()
        try undoable(um) { _ = try m.pasteWrite([0xAA], selection: sel, allowExtend: false) }
        XCTAssertEqual(content(m), [0x00, 0xAA, 0x22, 0x33])
        um.undo()
        m.isFixedSize = true
        XCTAssertThrowsError(try m.pasteInsert([0xAA], selection: sel)) { e in
            guard case EditError.fixedSize = e else { return XCTFail("\(e)") }
        }
        XCTAssertEqual(content(m), [0x00, 0x11, 0x22, 0x33])
        try undoable(um) { _ = try m.pasteWrite([0xAA], selection: sel, allowExtend: false) }
        XCTAssertEqual(content(m), [0x00, 0xAA, 0x22, 0x33])
    }

    func testPasteWritePastEOFRequiresConsent() throws {
        let (m, _) = model([0x00, 0x11])
        XCTAssertThrowsError(try m.pasteWrite([1, 2, 3], selection: ByteSelection(caret: 1), allowExtend: false)) { e in
            XCTAssertEqual(e as? EditError, .wouldExtend(newLength: 4))
        }
        XCTAssertEqual(m.pasteWriteResultLength(3, selection: ByteSelection(caret: 1)), 4)
        _ = try m.pasteWrite([1, 2, 3], selection: ByteSelection(caret: 1), allowExtend: true)
        XCTAssertEqual(content(m), [0x00, 1, 2, 3])
        m.isFixedSize = true
        XCTAssertThrowsError(try m.pasteWrite([9, 9], selection: ByteSelection(caret: 3), allowExtend: true))
        XCTAssertEqual(content(m), [0x00, 1, 2, 3])
    }

    func testFillTruncatesPattern() throws {
        var bytes = [UInt8](repeating: 0x11, count: 9)
        let (m, um) = model(bytes)
        try undoable(um) { _ = try m.fill(2..<7, pattern: [0xDE, 0xAD], selection: ByteSelection(caret: 0)) }
        bytes.replaceSubrange(2..<7, with: [0xDE, 0xAD, 0xDE, 0xAD, 0xDE])
        XCTAssertEqual(content(m), bytes)
        XCTAssertEqual(m.length, 9)
        // Large fill uses a pattern piece, not memory.
        _ = try m.fill(0..<9, pattern: [0x01, 0x02, 0x03], selection: ByteSelection(caret: 0))
        XCTAssertEqual(content(m), [1, 2, 3, 1, 2, 3, 1, 2, 3])
    }

    func testInsertBytesPattern() throws {
        let (m, _) = model([0xFF, 0xFF])
        _ = try m.insertBytes(at: 1, count: 5, pattern: [0xAB, 0xCD], selection: ByteSelection(caret: 1))
        XCTAssertEqual(content(m), [0xFF, 0xAB, 0xCD, 0xAB, 0xCD, 0xAB, 0xFF])
        XCTAssertThrowsError(try m.insertBytes(at: 0, count: 0, pattern: [1], selection: ByteSelection(caret: 0)))
        XCTAssertThrowsError(try m.insertBytes(at: 0, count: 3, pattern: [], selection: ByteSelection(caret: 0)))
    }

    func testSelectionInclusiveConventions() {
        let s = ByteSelection(range: 0x0F..<0x11)
        XCTAssertEqual(s.range.count, 2)
        XCTAssertEqual(s.inclusiveEnd, 0x10)
        let one = ByteSelection(range: 0x25F..<0x260)
        XCTAssertEqual(one.range.count, 1)
        XCTAssertEqual(one.inclusiveEnd, 0x25F)
    }

    // MARK: Bookmarks

    func testBookmarksTrackEdits() throws {
        let (m, um) = model(Array(0..<16))
        m.setBookmark(1, at: 8)
        m.setBookmark(2, at: 3)
        try undoable(um) { _ = try m.pasteInsert([0xAA, 0xBB], selection: ByteSelection(caret: 5)) }
        XCTAssertEqual(m.bookmarks[1], 10)
        XCTAssertEqual(m.bookmarks[2], 3)
        // Insertion exactly at the marked byte moves it with the byte.
        try undoable(um) { _ = try m.pasteInsert([0xCC], selection: ByteSelection(caret: 10)) }
        XCTAssertEqual(m.bookmarks[1], 11)
        // Deleting the marked byte removes the marker; undo restores it.
        try undoable(um) { _ = try m.deleteSelection(ByteSelection(range: 11..<12)) }
        XCTAssertNil(m.bookmarks[1])
        um.undo()
        XCTAssertEqual(m.bookmarks[1], 11)
        // Overwriting keeps it.
        try undoable(um) { _ = try m.pasteWrite([0, 0, 0], selection: ByteSelection(caret: 10), allowExtend: false) }
        XCTAssertEqual(m.bookmarks[1], 11)
    }

    // MARK: Typing / nibble units

    func testTypingOverwriteAndInsert() throws {
        let (m, um) = model([0x00, 0x11])
        try undoable(um) { _ = try m.typeByte(0xAB, at: 0, mode: .overwrite, selection: ByteSelection(caret: 0)) }
        XCTAssertEqual(content(m), [0xAB, 0x11])
        try undoable(um) { _ = try m.typeByte(0xCD, at: 2, mode: .overwrite, selection: ByteSelection(caret: 2)) }
        XCTAssertEqual(content(m), [0xAB, 0x11, 0xCD]) // typing at EOF appends
        try undoable(um) { _ = try m.typeByte(0xEE, at: 1, mode: .insert, selection: ByteSelection(caret: 1)) }
        XCTAssertEqual(content(m), [0xAB, 0xEE, 0x11, 0xCD])
        um.undo(); um.undo(); um.undo()
        XCTAssertEqual(content(m), [0x00, 0x11])
        um.redo()
        XCTAssertEqual(content(m), [0xAB, 0x11])
    }

    func testEmptyDocumentAcceptsInput() throws {
        let (m, _) = model([])
        XCTAssertEqual(m.length, 0)
        _ = try m.typeByte(0x41, at: 0, mode: .overwrite, selection: ByteSelection(caret: 0))
        XCTAssertEqual(content(m), [0x41])
    }

    // MARK: Piece tree

    func testPieceTreeBalancedAndCoalesced() throws {
        let (m, _) = model([UInt8](repeating: 0, count: 1000))
        for i in 0..<500 { _ = try m.typeByte(UInt8(i & 0xFF), at: Int64(100 + i), mode: .insert, selection: ByteSelection(caret: Int64(100 + i))) }
        XCTAssertTrue(m.table.validate())
        // Sequential typing coalesces into one added piece between the two halves of the original.
        XCTAssertEqual(m.table.pieceCount, 3)
        for i in stride(from: 0, to: 1400, by: 3) {
            _ = try m.pasteWrite([0xFF], selection: ByteSelection(caret: Int64(i)), allowExtend: false)
        }
        XCTAssertTrue(m.table.validate())
        XCTAssertLessThan(m.table.height, 2 * Int(log2(Double(m.table.pieceCount)) + 2))
    }

    func testRandomizedAgainstOracle() throws {
        var rng = SystemRandomNumberGenerator()
        for round in 0..<40 {
            let initial = (0..<Int.random(in: 0...300, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            let (m, um) = model(initial)
            var oracle = initial
            var history: [[UInt8]] = [initial]
            for _ in 0..<150 {
                let op = Int.random(in: 0..<6, using: &rng)
                let len = oracle.count
                let a = Int.random(in: 0...len, using: &rng)
                let b = Int.random(in: a...min(len, a + 20), using: &rng)
                let payload = (0..<Int.random(in: 1...12, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
                switch op {
                case 0:
                    try undoable(um) { _ = try m.pasteInsert(payload, selection: ByteSelection(range: Int64(a)..<Int64(b))) }
                    oracle.replaceSubrange(a..<b, with: payload)
                case 1:
                    try undoable(um) { _ = try m.pasteWrite(payload, selection: ByteSelection(range: Int64(a)..<Int64(b)), allowExtend: true) }
                    let end = min(oracle.count, a + payload.count)
                    oracle.replaceSubrange(a..<end, with: payload)
                case 2:
                    guard b > a else { continue }
                    try undoable(um) { _ = try m.deleteSelection(ByteSelection(range: Int64(a)..<Int64(b))) }
                    oracle.removeSubrange(a..<b)
                case 3:
                    guard b > a else { continue }
                    try undoable(um) { _ = try m.fill(Int64(a)..<Int64(b), pattern: payload, selection: ByteSelection(caret: 0)) }
                    for i in a..<b { oracle[i] = payload[(i - a) % payload.count] }
                case 4:
                    if history.count > 1 && um.canUndo {
                        um.undo(); history.removeLast(); oracle = history.last!
                        XCTAssertEqual(content(m), oracle, "round \(round) undo")
                    }
                    continue
                default:
                    let c = Int.random(in: 1...40, using: &rng)
                    try undoable(um) { _ = try m.insertBytes(at: Int64(a), count: Int64(c), pattern: payload, selection: ByteSelection(caret: 0)) }
                    oracle.insert(contentsOf: (0..<c).map { payload[$0 % payload.count] }, at: a)
                }
                history.append(oracle)
                XCTAssertEqual(m.length, Int64(oracle.count))
                XCTAssertEqual(content(m), oracle, "round \(round) op \(op)")
                XCTAssertTrue(m.table.validate())
                // Random range reads
                if !oracle.isEmpty {
                    let x = Int.random(in: 0..<oracle.count), y = Int.random(in: x...oracle.count)
                    XCTAssertEqual(try m.table.bytes(Int64(x)..<Int64(y)), Array(oracle[x..<y]))
                }
            }
            // Save and verify the bytes on disk independently.
            let url = tempURL("oracle-\(round).bin")
            _ = try SaveEngine.save(m.table, to: url)
            XCTAssertEqual([UInt8](try Data(contentsOf: url)), oracle)
            try? FileManager.default.removeItem(at: url)
        }
    }

    func testSnapshotsAreStableAcrossEdits() throws {
        let (m, _) = model([1, 2, 3, 4])
        let snap = m.snapshot()
        _ = try m.pasteInsert([9, 9], selection: ByteSelection(caret: 0))
        XCTAssertEqual(try snap.table.allBytes(), [1, 2, 3, 4])
        XCTAssertNotEqual(snap.revision, m.revision)
    }

    func testAddStoreSpillsToDisk() throws {
        let store = AddStore(memoryLimit: 1000)
        let a = try store.append([UInt8](repeating: 7, count: 900))
        let b = try store.append((0..<500).map { UInt8($0 & 0xFF) })
        XCTAssertEqual(a, 0); XCTAssertEqual(b, 900)
        var out = [UInt8](repeating: 0, count: 500)
        try out.withUnsafeMutableBytes { try store.read(900, count: 500, into: $0.baseAddress!) }
        XCTAssertEqual(out, (0..<500).map { UInt8($0 & 0xFF) })
    }

    // MARK: Files

    func tempURL(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hexomen-tests-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    func testFileSourceAndSaveCopy() throws {
        let url = tempURL("slice.bin")
        try Data((0..<200_000).map { UInt8($0 % 251) }).write(to: url)
        let src = try FileByteSource(url: url, pageSize: 4096, maxPages: 4)
        let um = UndoManager(); um.groupsByEvent = false
        let m = ByteDocumentModel(baseline: src, undoManager: um)
        um.beginUndoGrouping()
        _ = try m.typeByte(0xEE, at: 5, mode: .overwrite, selection: ByteSelection(caret: 5))
        um.endUndoGrouping()
        XCTAssertTrue(m.isDirty)
        XCTAssertEqual(m.changedRanges(), [5..<6])
        let copy = tempURL("slice-copy.bin")
        try? FileManager.default.removeItem(at: copy)
        _ = try SaveEngine.save(m.table, to: copy)
        var expected = (0..<200_000).map { UInt8($0 % 251) }
        expected[5] = 0xEE
        XCTAssertEqual([UInt8](try Data(contentsOf: copy)), expected)
        // Original untouched by Save As.
        XCTAssertEqual([UInt8](try Data(contentsOf: url))[5], 5)
        // Save in place (atomic), then undo still works because the old source stays open.
        _ = try SaveEngine.save(m.table, to: url)
        let newSrc = try FileByteSource(url: url)
        m.rebase(on: newSrc)
        XCTAssertFalse(m.isDirty)
        XCTAssertEqual(m.changedRanges(), [])
        um.undo()
        XCTAssertEqual(m.byte(at: 5), 5)
        XCTAssertTrue(m.isDirty)
    }

    func testSavePreservesPermissionsAndXattrs() throws {
        let url = tempURL("perm.bin")
        try? FileManager.default.removeItem(at: url)
        try Data([1, 2, 3]).write(to: url)
        chmod(url.path, 0o640)
        _ = setxattr(url.path, "app.hexomen.test", "hello", 5, 0, 0)
        let m = ByteDocumentModel(bytes: [9, 9, 9, 9])
        _ = try SaveEngine.save(m.table, to: url)
        var st = stat(); stat(url.path, &st)
        XCTAssertEqual(st.st_mode & 0o777, 0o640)
        var buf = [UInt8](repeating: 0, count: 5)
        XCTAssertEqual(getxattr(url.path, "app.hexomen.test", &buf, 5, 0, 0), 5)
        XCTAssertEqual([UInt8](try Data(contentsOf: url)), [9, 9, 9, 9])
    }

    func testSaveThroughSymlinkKeepsLink() throws {
        let target = tempURL("target.bin"), link = tempURL("link.bin")
        try? FileManager.default.removeItem(at: target); try? FileManager.default.removeItem(at: link)
        try Data([1]).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        _ = try SaveEngine.save(MemoryReader([5, 6]), to: link)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual([UInt8](try Data(contentsOf: target)), [5, 6])
    }

    func testHardLinkRequiresDecision() throws {
        let a = tempURL("hl-a.bin"), b = tempURL("hl-b.bin")
        try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b)
        try Data([1, 2]).write(to: a)
        XCTAssertEqual(link(a.path, b.path), 0)
        XCTAssertThrowsError(try SaveEngine.save(MemoryReader([3]), to: a)) { e in
            guard case SaveError.hardLinkDecisionRequired(2) = e else { return XCTFail("\(e)") }
        }
        var o = SaveOptions(); o.hardLinks = .writeInPlace
        let out = try SaveEngine.save(MemoryReader([3, 4, 5]), to: a, options: o)
        XCTAssertTrue(out.baselineInvalidated)
        XCTAssertEqual([UInt8](try Data(contentsOf: b)), [3, 4, 5]) // link preserved
        o.hardLinks = .replaceBreakingLink
        _ = try SaveEngine.save(MemoryReader([7]), to: a, options: o)
        XCTAssertEqual([UInt8](try Data(contentsOf: a)), [7])
        XCTAssertEqual([UInt8](try Data(contentsOf: b)), [3, 4, 5])
    }

    func testSaveIntoReadOnlyDirectoryFailsAndKeepsOriginal() throws {
        let dir = tempURL("ro-dir")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("f.bin")
        try? FileManager.default.removeItem(at: f)
        try Data([1, 2, 3]).write(to: f)
        chmod(dir.path, 0o555)
        defer { chmod(dir.path, 0o755) }
        XCTAssertThrowsError(try SaveEngine.save(MemoryReader([9]), to: f))
        XCTAssertEqual([UInt8](try Data(contentsOf: f)), [1, 2, 3])
    }

    func testCancelledSaveLeavesOriginal() throws {
        let f = tempURL("cancel.bin")
        try Data([1, 2, 3]).write(to: f)
        let token = CancellationToken(); token.cancel()
        XCTAssertThrowsError(try SaveEngine.save(MemoryReader([UInt8](repeating: 0, count: 10_000)), to: f, cancel: token))
        XCTAssertEqual([UInt8](try Data(contentsOf: f)), [1, 2, 3])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: f.deletingLastPathComponent().path).filter { $0.contains("cancel.bin.hexomen") }
        XCTAssertEqual(leftovers, [])
    }

    func testExternalTruncationDoesNotCrash() throws {
        let f = tempURL("trunc.bin")
        try Data([UInt8](repeating: 1, count: 300_000)).write(to: f)
        let src = try FileByteSource(url: f, pageSize: 4096, maxPages: 2)
        let t = PieceTable(source: src)
        truncate(f.path, 1000)
        XCTAssertThrowsError(try t.bytes(200_000..<200_010))
        XCTAssertEqual(try t.bytes(0..<10), [UInt8](repeating: 1, count: 10))
        XCTAssertEqual(src.currentFileIdentity()?.size, 1000)
    }

    func testSparseFileBeyond4GiB() throws {
        let f = tempURL("sparse.bin")
        try? FileManager.default.removeItem(at: f)
        FileManager.default.createFile(atPath: f.path, contents: nil)
        let fh = try FileHandle(forWritingTo: f)
        try fh.seek(toOffset: 0x1_0000_0010)
        try fh.write(contentsOf: Data([0x5A]))
        try fh.truncate(atOffset: 0x1_0000_1000)
        try fh.close()
        defer { try? FileManager.default.removeItem(at: f) }
        let m = ByteDocumentModel(baseline: try FileByteSource(url: f))
        XCTAssertEqual(m.length, 0x1_0000_1000)
        XCTAssertEqual(m.byte(at: 0x1_0000_0010), 0x5A)
        XCTAssertEqual(m.byte(at: 0x1_0000_000F), 0)
        XCTAssertEqual(m.byte(at: 0x1_0000_0011), 0)
        _ = try m.typeByte(0xA5, at: 0x1_0000_0010, mode: .overwrite, selection: ByteSelection(caret: 0x1_0000_0010))
        XCTAssertEqual(m.byte(at: 0x1_0000_0010), 0xA5)
        XCTAssertEqual(m.byte(at: 0x10), 0)
        XCTAssertEqual(m.changedRanges(), [0x1_0000_0010..<0x1_0000_0011])
        // Saving keeps the file sparse (zero chunks become holes) and the bytes exact.
        let out = tempURL("sparse-out.bin")
        try? FileManager.default.removeItem(at: out)
        defer { try? FileManager.default.removeItem(at: out) }
        _ = try SaveEngine.save(m.table, to: out)
        let h = try FileHandle(forReadingFrom: out)
        try h.seek(toOffset: 0x1_0000_0010); XCTAssertEqual(try h.read(upToCount: 1), Data([0xA5]))
        try h.seek(toOffset: 0x10); XCTAssertEqual(try h.read(upToCount: 1), Data([0]))
        try h.close()
        let values = try out.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        XCTAssertEqual(values.fileSize, 0x1_0000_1000)
        XCTAssertLessThan(values.totalFileAllocatedSize ?? .max, 64 << 20, "output should stay sparse")
    }

    func testNumberParsing() {
        XCTAssertEqual(NumberParser.parseOffset("0x25F"), 0x25F)
        XCTAssertEqual(NumberParser.parseOffset("25F"), 0x25F)
        XCTAssertEqual(NumberParser.parseOffset("100", defaultRadix: .decimal), 100)
        XCTAssertEqual(NumberParser.parseOffset("0o17"), 15)
        XCTAssertEqual(NumberParser.parseOffset("1_0000_0010"), 0x1_0000_0010)
        XCTAssertNil(NumberParser.parseOffset("FFFFFFFFFFFFFFFF"))
        XCTAssertNil(NumberParser.parseOffset("zz"))
        XCTAssertEqual(try NumberParser.parseHexBytes("AA bb\n0c").get(), [0xAA, 0xBB, 0x0C])
        XCTAssertEqual(NumberParser.parseHexBytes("AAB"), .failure(.oddDigits(position: 3)))
        if case .failure(.invalidCharacter("G", _)) = NumberParser.parseHexBytes("AG") {} else { XCTFail() }
        if case .failure(.oddDigits) = NumberParser.parseHexBytes("A B") {} else { XCTFail() }
    }

    func testRawDeviceAccessDeniedWithoutPrivileges() throws {
        try XCTSkipIf(getuid() == 0, "running as root")
        let dev = URL(fileURLWithPath: "/dev/rdisk0")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: dev.path))
        XCTAssertThrowsError(try FileByteSource(url: dev)) { e in
            guard case let ByteSourceError.io(code, _) = e else { return XCTFail("\(e)") }
            XCTAssertTrue(code == EACCES || code == EPERM, "errno \(code)")
        }
    }
}
