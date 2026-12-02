// System-level UI test through the macOS Accessibility API (the same interface VoiceOver uses).
// Runs as a separate process: launches Hexomen, inspects the AX tree, presses menu items and buttons
// with AXPress, types with CGEventPostToPid, and checks announced values and bytes on disk.
// Needs Accessibility permission for the invoking terminal. Usage:
//   swift scripts/ax-uitest.swift [path/to/Hexomen.app]
import AppKit
import ApplicationServices

let appPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1]
    : FileManager.default.currentDirectoryPath + "/build.noindex/dd/Build/Products/Debug/Hexomen.app"
guard AXIsProcessTrusted() else { print("FAIL: this terminal needs Accessibility permission"); exit(2) }

var pass = 0, fail = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok { pass += 1; print("  ok   \(name)") } else { fail += 1; print("  FAIL \(name) \(detail())") }
}
func wait(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

// Fixture
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hexomen-ax-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let fixture = dir.appendingPathComponent("ax.bin")
try! Data((0..<64).map { UInt8($0) }).write(to: fixture)

// Launch
let p = Process()
p.executableURL = URL(fileURLWithPath: appPath + "/Contents/MacOS/Hexomen")
p.arguments = ["-openFile", fixture.path, "-uiTestHeadless"]
try! p.run()
defer { if p.isRunning { p.terminate() } }
let pid = p.processIdentifier
let app = AXUIElementCreateApplication(pid)
wait(2.5)
wait(1)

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
// AXWindows can be empty when the window sits on a non-visible Space; AXMainWindow still resolves it.
func mainWindow() -> AXUIElement? { attr(app, kAXMainWindowAttribute).map { $0 as! AXUIElement } }
func byId(_ root: AXUIElement, _ id: String) -> AXUIElement? {
    let start = root == app ? (mainWindow() ?? app) : root
    return find(start) { (attr($0, "AXIdentifier") as? String) == id }
}
func value(_ e: AXUIElement?) -> String { e.flatMap { attr($0, kAXValueAttribute) as? String } ?? "" }
func press(_ e: AXUIElement?) -> Bool { e.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false }
func menuItem(_ menu: String, _ item: String) -> AXUIElement? {
    guard let bar = attr(app, kAXMenuBarAttribute).map({ $0 as! AXUIElement }),
          let top = children(bar).first(where: { (attr($0, kAXTitleAttribute) as? String) == menu }) else { return nil }
    // Reading the whole menu makes AppKit validate it (titles and enabled states), as opening it would.
    func touch(_ e: AXUIElement) { _ = attr(e, kAXTitleAttribute); _ = attr(e, kAXEnabledAttribute); children(e).forEach(touch) }
    touch(top)
    wait(0.3)
    // Exact title, or a prefix for dynamic titles such as "Undo Typing".
    return find(top) { e in
        guard (attr(e, kAXRoleAttribute) as? String) == "AXMenuItem", let t = attr(e, kAXTitleAttribute) as? String else { return false }
        return t == item || (item == "Undo" && t.hasPrefix("Undo "))
    }
}
let keyCodes: [Character: CGKeyCode] = ["a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23,
                                        "6": 22, "7": 26, "8": 28, "9": 25, "z": 6, "h": 4, "i": 34]
func key(_ code: CGKeyCode, _ flags: CGEventFlags = [], char: String? = nil) {
    for down in [true, false] {
        let ev = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        ev.flags = flags
        if let c = char { var u = Array(c.utf16); ev.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u) }
        ev.postToPid(pid)
        wait(0.05)
    }
    wait(0.15)
}
func type(_ s: String) { for ch in s { key(keyCodes[Character(ch.lowercased())] ?? 0, char: String(ch)) } }

print("Accessibility tree")
let window = mainWindow()
check("document window exposed", window != nil)
let grid = byId(app, "hexGrid")
check("grid exposed with identifier hexGrid", grid != nil)
check("grid role is AXTextArea", (grid.flatMap { attr($0, kAXRoleAttribute) as? String }) == "AXTextArea")
check("grid has a label", (grid.flatMap { attr($0, kAXDescriptionAttribute) as? String } ?? "").contains("Hex editor"))
check("grid value announces offset, byte, pane", value(grid).contains("Offset 00000000") && value(grid).contains("byte 00") && value(grid).contains("hex pane"), value(grid))
check("status bar offset readable", value(byId(app, "statusOffset")).contains("00000000"), value(byId(app, "statusOffset")))
check("inspector table exposed", byId(app, "inspectorTable") != nil)

print("Keyboard into the process (CGEvent)")
// Focus the grid via AX, then type real key events.
if let g = grid { AXUIElementSetAttributeValue(g, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
wait(0.3)
type("ab")
check("typing A B commits a byte and moves the caret", value(grid).contains("Offset 00000001"), value(grid))
key(124) // right arrow
check("arrow key moves the caret", value(grid).contains("Offset 00000002"), value(grid))
key(124, .maskShift); key(124, .maskShift)
check("shift+arrow extends; selection announced", value(grid).contains("selection 2 bytes"), value(grid))
key(48) // tab
check("Tab switches to the text pane", value(grid).contains("text pane"), value(grid))
key(48)

print("Menus and sheets via AXPress")
check("Edit ▸ Undo Typing enabled after typing", (menuItem("Edit", "Undo").flatMap { attr($0, kAXEnabledAttribute) as? Bool }) == true)
check("Edit ▸ Undo pressed", press(menuItem("Edit", "Undo")))
wait(0.4)
check("undo restored byte 00 at offset 0", value(grid).contains("Offset 00000000") && value(grid).contains("byte 00"), value(grid))
check("Search ▸ Go To… opens a sheet", press(menuItem("Search", "Go To…")))
wait(0.6)
let offsetField = byId(app, "offset")
check("Go To sheet has the offset field", offsetField != nil)
if let f = offsetField { AXUIElementSetAttributeValue(f, kAXValueAttribute as CFString, "2A" as CFString) }
check("OK pressed", press(byId(app, "formOK")))
wait(0.5)
check("caret moved to 0x2A", value(grid).contains("Offset 0000002A"), value(grid))
check("Search ▸ Find… opens", press(menuItem("Search", "Find…")))
wait(0.6)
if let tabs = byId(app, "findTabs"), let hexTab = find(tabs, { (attr($0, kAXTitleAttribute) as? String) == "Hex" && (attr($0, kAXRoleAttribute) as? String) == "AXRadioButton" }) { _ = press(hexTab) }
wait(0.3)
if let f = byId(app, "findHex") { AXUIElementSetAttributeValue(f, kAXValueAttribute as CFString, "10 11" as CFString) }
check("Find All pressed", press(byId(app, "findAllButton")))
wait(1.0)
let results = byId(app, "searchResults")
check("results table lists one match", (results.flatMap { attr($0, kAXRowsAttribute) as? [AXUIElement] })?.count == 1)
check("match selected and announced", value(grid).contains("selection 2 bytes from 00000010"), value(grid))

print("Save through the menu")
if let g = grid { AXUIElementSetAttributeValue(g, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
key(126, .maskCommand) // ⌘↑ document start
type("ff")
check("File ▸ Save pressed", press(menuItem("File", "Save")))
wait(1.0)
let onDisk = (try? Data(contentsOf: fixture)) ?? Data()
check("byte 0 saved as FF on disk", onDisk.first == 0xFF, "\(onDisk.prefix(4).map { String(format: "%02X", $0) })")

p.terminate()
print("\nPASS=\(pass) FAIL=\(fail)")
exit(fail == 0 ? 0 : 1)
