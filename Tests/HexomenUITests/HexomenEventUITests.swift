import XCTest

/// UI tests that need no Accessibility permission, so they also run under plain `xcodebuild test`.
/// The built app replays real NSEvent key presses, mouse clicks/drags, menu key equivalents and sheet
/// input through its normal responder chain (`-script`), then dumps the editor state (`-dumpState`).
final class HexomenEventUITests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hexomen-evui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    var appBinary: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Hexomen.app/Contents/MacOS/Hexomen")
    }

    func fixture(_ name: String, _ bytes: [UInt8]) throws -> URL {
        let u = dir.appendingPathComponent(name)
        try Data(bytes).write(to: u)
        return u
    }

    /// Launches the app on `file`, runs the event script and returns the dumped state as key/value pairs.
    func run(_ file: URL, _ script: String, file f: StaticString = #filePath, line: UInt = #line) throws -> [String: String] {
        let out = dir.appendingPathComponent("state-\(UUID().uuidString).txt")
        let p = Process()
        p.executableURL = appBinary
        p.arguments = ["-openFile", file.path, "-script", script, "-dumpState", out.path, "-quitAfterCapture", "-uiTestHeadless"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
        let deadline = Date().addingTimeInterval(60)
        while p.isRunning && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        if p.isRunning { p.terminate(); XCTFail("app did not finish", file: f, line: line) }
        let text = try String(contentsOf: out, encoding: .utf8)
        var d: [String: String] = [:]
        for l in text.split(separator: "\n") { let kv = l.split(separator: "=", maxSplits: 1); if kv.count == 2 { d[String(kv[0])] = String(kv[1]) } }
        return d
    }

    func testNibbleTypingAndUndoShortcut() throws {
        let f = try fixture("a.bin", [0x00, 0x11, 0x22, 0x33])
        XCTAssertEqual(try run(f, "key:cmd+up;keys:ab")["bytes"], "AB 11 22 33")
        XCTAssertEqual(try run(f, "key:cmd+up;keys:ab;key:cmd+z")["bytes"], "00 11 22 33")
        XCTAssertEqual(try run(f, "key:cmd+up;keys:a;key:escape")["bytes"], "00 11 22 33")
    }

    func testMouseClickShiftClickAndDragAcrossRows() throws {
        let f = try fixture("b.bin", (0..<64).map { UInt8($0) })
        XCTAssertEqual(try run(f, "click:5")["caret"], "5")
        XCTAssertEqual(try run(f, "click:2;shiftclick:6")["selection"], "2..<7")
        XCTAssertEqual(try run(f, "drag:0F-10")["selection"], "15..<17")
    }

    func testPasteInsertAndPasteWriteShortcuts() throws {
        let f = try fixture("c.bin", (0..<16).map { UInt8($0) })
        XCTAssertEqual(try run(f, "click:1;shiftclick:2;key:cmd+c;click:8;key:cmd+v")["bytes"], "00 01 02 03 04 05 06 07 01 02 08 09 0A 0B 0C 0D 0E 0F")
        XCTAssertEqual(try run(f, "click:1;shiftclick:2;key:cmd+c;click:8;key:cmd+b")["bytes"], "00 01 02 03 04 05 06 07 01 02 0A 0B 0C 0D 0E 0F")
    }

    func testGoToAndSelectBlockSheets() throws {
        let f = try fixture("d.bin", [UInt8](repeating: 0, count: 0x400))
        XCTAssertEqual(try run(f, "key:cmd+l;wait:0.3;field:offset=25F;button:formOK")["caret"], "607")
        XCTAssertEqual(try run(f, "key:cmd+e;wait:0.3;field:start=25F;popup:mode=0;field:endOrLength=25F;button:formOK")["selection"], "607..<608")
        XCTAssertEqual(try run(f, "key:cmd+e;wait:0.3;field:start=0;field:endOrLength=1;popup:valueUnit=1;button:formOK")["selection"], "0..<1024")
    }

    func testDeleteBlockBySize() throws {
        let f = try fixture("del.bin", (0..<4096).map { UInt8($0 & 0xFF) })
        let st = try run(f, "key:cmd+shift+e;wait:0.3;field:start=0;field:endOrLength=1;popup:valueUnit=1;button:formOK;wait:0.3")
        XCTAssertEqual(st["length"], "3072")
        XCTAssertEqual(st["bytes"]?.prefix(11), "00 01 02 03")
    }

    func testFindAllAndReplaceAllSheets() throws {
        let f = try fixture("e.bin", Array("xx hello yy Hello".utf8))
        XCTAssertEqual(try run(f, "key:cmd+f;wait:0.3;tab:0;field:findText=hello;button:findAllButton;wait:0.8")["searchResults"], "2")
        let r = try fixture("r.bin", [0xAA, 0xAA, 0xAA])
        XCTAssertEqual(try run(r, "key:cmd+opt+f;wait:0.3;tab:1;field:findHex=AA AA;field:replaceHex=AA AA AA;button:replaceAllButton;wait:0.8")["length"], "4")
    }

    func testSaveShortcutWritesBytes() throws {
        let f = try fixture("s.bin", [0x00, 0x11, 0x22, 0x33])
        let st = try run(f, "click:0;keys:ff;key:cmd+s;wait:0.8")
        XCTAssertEqual(st["dirty"], "false")
        XCTAssertEqual([UInt8](try Data(contentsOf: f)), [0xFF, 0x11, 0x22, 0x33])
    }
}
