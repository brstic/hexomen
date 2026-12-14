import XCTest
import AppKit
import ApplicationServices

/// UI tests of the normal entry points (grid, keyboard, menus, sheets, results, save). The built
/// Hexomen.app is launched as a separate process and driven only through the macOS Accessibility API
/// (what VoiceOver uses) and real keyboard events posted to the process.
final class HexomenUITests: XCTestCase {
    var process: Process!
    var app: AXUIElement!
    var fixture: URL!

    static var appURL: URL {
        // Built products directory of this test bundle contains Hexomen.app.
        let products = Bundle(for: HexomenUITests.self).bundleURL.deletingLastPathComponent()
        return products.appendingPathComponent("Hexomen.app")
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(AXIsProcessTrusted(), "The test runner needs Accessibility permission (System Settings ▸ Privacy & Security ▸ Accessibility).")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hexomen-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fixture = dir.appendingPathComponent("fixture.bin")
        try Data((0..<64).map { UInt8($0) }).write(to: fixture)
        process = Process()
        process.executableURL = Self.appURL.appendingPathComponent("Contents/MacOS/Hexomen")
        process.arguments = ["-openFile", fixture.path, "-uiTestHeadless"]
        try process.run()
        app = AXUIElementCreateApplication(process.processIdentifier)
        XCTAssertTrue(waitFor(10) { self.grid != nil }, "document window with the grid did not appear")
        // Make the document window main and focused (as assistive tools do) so menu commands
        // validate and route through its responder chain even though the app was launched in the background.
        wait(0.5)
        if let w = mainWindow {
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(w, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }
        focusGrid()
    }

    override func tearDown() {
        if process?.isRunning == true { process.terminate(); process.waitUntilExit() }
    }

    // MARK: AX helpers

    func wait(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    func waitFor(_ timeout: Double, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; wait(0.1) }
        return cond()
    }
    func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
        var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
    }
    func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
    func find(_ e: AXUIElement, depth: Int = 0, _ pred: (AXUIElement) -> Bool) -> AXUIElement? {
        if pred(e) { return e }
        guard depth < 30 else { return nil }
        for c in children(e) { if let f = find(c, depth: depth + 1, pred) { return f } }
        return nil
    }
    /// AXWindows may be empty when the window is on a non-visible Space; AXMainWindow still resolves it.
    var mainWindow: AXUIElement? { attr(app, kAXMainWindowAttribute).map { $0 as! AXUIElement } }
    func element(_ id: String) -> AXUIElement? { mainWindow.flatMap { w in find(w) { (attr($0, "AXIdentifier") as? String) == id } } }
    var grid: AXUIElement? { element("hexGrid") }
    var gridValue: String { grid.flatMap { attr($0, kAXValueAttribute) as? String } ?? "" }
    func focusGrid() { if let g = grid { AXUIElementSetAttributeValue(g, kAXFocusedAttribute as CFString, kCFBooleanTrue) }; wait(0.3) }
    func press(_ e: AXUIElement?) -> Bool { e.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false }
    func setValue(_ id: String, _ v: String) { if let e = element(id) { AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, v as CFString) } }

    func menuItem(_ menu: String, _ title: String) -> AXUIElement? {
        guard let bar = attr(app, kAXMenuBarAttribute).map({ $0 as! AXUIElement }),
              let top = children(bar).first(where: { (attr($0, kAXTitleAttribute) as? String) == menu }) else { return nil }
        // Reading the menu makes AppKit validate it, as opening it would.
        func touch(_ e: AXUIElement) { _ = attr(e, kAXTitleAttribute); _ = attr(e, kAXEnabledAttribute); children(e).forEach(touch) }
        touch(top); wait(0.3)
        return find(top) { e in
            guard (attr(e, kAXRoleAttribute) as? String) == "AXMenuItem", let t = attr(e, kAXTitleAttribute) as? String else { return false }
            return t == title || (title == "Undo" && t.hasPrefix("Undo "))
        }
    }

    static let codes: [Character: CGKeyCode] = ["a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "h": 4, "i": 34, "0": 29, "1": 18,
                                                "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25]
    func key(_ code: CGKeyCode, _ flags: CGEventFlags = [], char: String? = nil) {
        for down in [true, false] {
            let ev = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
            ev.flags = flags
            if let c = char { var u = Array(c.utf16); ev.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u) }
            ev.postToPid(process.processIdentifier)
            wait(0.05)
        }
        wait(0.15)
    }
    func type(_ s: String) { for ch in s { key(Self.codes[Character(ch.lowercased())] ?? 0, char: String(ch)) } }
    enum K { static let left: CGKeyCode = 123, right: CGKeyCode = 124, down: CGKeyCode = 125, up: CGKeyCode = 126, tab: CGKeyCode = 48, escape: CGKeyCode = 53 }

    // MARK: Tests

    func testAccessibilityTreeAnnouncesState() {
        XCTAssertNotNil(mainWindow)
        XCTAssertEqual(grid.flatMap { attr($0, kAXRoleAttribute) as? String }, "AXTextArea")
        XCTAssertTrue((grid.flatMap { attr($0, kAXDescriptionAttribute) as? String } ?? "").contains("Hex editor"))
        XCTAssertTrue(gridValue.contains("Offset 00000000") && gridValue.contains("byte 00") && gridValue.contains("hex pane"), gridValue)
        XCTAssertNotNil(element("statusOffset"))
        XCTAssertNotNil(element("inspectorTable"))
    }

    func testNibbleTypingArrowsSelectionAndTab() {
        type("ab")
        XCTAssertTrue(gridValue.contains("Offset 00000001"), gridValue)
        key(K.right)
        XCTAssertTrue(gridValue.contains("Offset 00000002"), gridValue)
        key(K.right, .maskShift); key(K.right, .maskShift)
        XCTAssertTrue(gridValue.contains("selection 2 bytes"), gridValue)
        key(K.tab)
        XCTAssertTrue(gridValue.contains("text pane"), gridValue)
    }

    func testPendingNibbleEscapeAndUndoMenu() {
        type("a"); key(K.escape)
        XCTAssertTrue(gridValue.contains("Offset 00000000") && gridValue.contains("byte 00"), "Esc must abandon the pending nibble: \(gridValue)")
        type("ff")
        let undo = menuItem("Edit", "Undo")
        XCTAssertEqual(undo.flatMap { attr($0, kAXEnabledAttribute) as? Bool }, true)
        XCTAssertTrue(press(undo))
        XCTAssertTrue(waitFor(2) { self.gridValue.contains("Offset 00000000") && self.gridValue.contains("byte 00") }, gridValue)
    }

    func testGoToSheet() {
        XCTAssertTrue(press(menuItem("Search", "Go To…")))
        XCTAssertTrue(waitFor(3) { self.element("offset") != nil })
        setValue("offset", "2A")
        XCTAssertTrue(press(element("formOK")))
        XCTAssertTrue(waitFor(2) { self.gridValue.contains("Offset 0000002A") }, gridValue)
    }

    func testSelectBlockSheetInclusiveEnd() {
        XCTAssertTrue(press(menuItem("Edit", "Select Block…")))
        XCTAssertTrue(waitFor(3) { self.element("start") != nil })
        // Default mode is "Length": start 0xF, length 2 → bytes 0xF and 0x10.
        setValue("start", "F"); setValue("endOrLength", "2")
        let readBack = ["start", "endOrLength"].map { self.element($0).flatMap { self.attr($0, kAXValueAttribute) as? String } ?? "nil" }
        XCTAssertEqual(readBack, ["F", "2"])
        XCTAssertTrue(press(element("formOK")))
        XCTAssertTrue(waitFor(2) { self.gridValue.contains("selection 2 bytes from 0000000F to 00000010") }, gridValue)
    }

    func testFindAllShowsResults() {
        XCTAssertTrue(press(menuItem("Search", "Find…")))
        XCTAssertTrue(waitFor(3) { self.element("findTabs") != nil })
        if let tabs = element("findTabs"), let hex = find(tabs, { (attr($0, kAXTitleAttribute) as? String) == "Hex" && (attr($0, kAXRoleAttribute) as? String) == "AXRadioButton" }) {
            _ = press(hex)
        }
        wait(0.3)
        setValue("findHex", "10 11")
        XCTAssertTrue(press(element("findAllButton")))
        XCTAssertTrue(waitFor(3) { (self.element("searchResults").flatMap { self.attr($0, kAXRowsAttribute) as? [AXUIElement] })?.count == 1 })
        XCTAssertTrue(gridValue.contains("selection 2 bytes from 00000010"), gridValue)
    }

    func testSaveThroughMenuWritesBytes() throws {
        key(K.up, .maskCommand)
        type("ff")
        XCTAssertTrue(press(menuItem("File", "Save")))
        XCTAssertTrue(waitFor(3) { (try? Data(contentsOf: self.fixture))?.first == 0xFF })
        XCTAssertEqual(try Data(contentsOf: fixture).count, 64)
    }
}
