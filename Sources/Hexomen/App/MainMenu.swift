import AppKit
import HexomenCore

/// Builds the complete menu bar in code. Commands target the first responder; the active
/// `DocumentWindowController` validates them from the document, selection and source capabilities.
/// Localizable UI string: English source strings are the keys (see Resources/en.lproj/Localizable.strings).
func L(_ s: String) -> String { NSLocalizedString(s, comment: "") }

enum MainMenu {
    typealias W = DocumentWindowController

    static func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], tag: Int = 0, target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: L(title), action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        i.tag = tag
        i.target = target
        return i
    }

    static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let i = NSMenuItem(title: L(title), action: nil, keyEquivalent: "")
        let m = NSMenu(title: L(title))
        items.forEach { m.addItem($0) }
        i.submenu = m
        return i
    }

    static func build() -> NSMenu {
        let main = NSMenu()
        let appDelegate = NSApp.delegate as AnyObject?

        // App menu
        main.addItem(submenu("Hexomen", [
            item("About Hexomen", #selector(AppDelegate.showAbout(_:)), target: appDelegate),
            .separator(),
            item("Settings…", #selector(AppDelegate.showSettings(_:)), ",", target: appDelegate),
            .separator(),
            servicesItem(),
            .separator(),
            item("Hide Hexomen", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Hexomen", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        // File
        main.addItem(submenu("File", [
            item("New", #selector(NSDocumentController.newDocument(_:)), "n"),
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"),
            recentItem(),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save", #selector(NSDocument.save(_:)), "s"),
            item("Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift]),
            item("Save All", #selector(W.saveAllDocuments(_:)), "s", [.command, .option]),
            item("Revert to Saved", #selector(NSDocument.revertToSaved(_:))),
            .separator(),
            item("Save Selection As…", #selector(W.saveSelectionAs(_:))),
            submenu("Import", [
                item("Intel HEX…", #selector(AppDelegate.importIntelHex(_:))),
                item("Motorola S-record…", #selector(AppDelegate.importSRecord(_:))),
            ]),
            submenu("Export", [
                item("Intel HEX…", #selector(W.exportIntelHex(_:))),
                item("Motorola S-record…", #selector(W.exportSRecord(_:))),
                .separator(),
                item("Source Code…", #selector(W.exportSourceCode(_:))),
                item("Formatted Dump (Text, HTML, RTF, TeX)…", #selector(W.exportFormatted(_:))),
                .separator(),
                item("Raw Binary (Flatten Segments)…", #selector(W.exportFlattened(_:))),
            ]),
            .separator(),
            item("Page Setup…", #selector(NSDocument.runPageLayout(_:)), "p", [.command, .shift]),
            item("Print…", #selector(NSDocument.printDocument(_:)), "p"),
        ]))

        // Edit
        main.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste Insert", #selector(NSText.paste(_:)), "v"),
            item("Paste Write", #selector(W.pasteWrite(_:)), "b"),
            item("Delete", #selector(NSText.delete(_:))),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            item("Select Block…", #selector(W.selectBlock(_:)), "e"),
            item("Delete Block…", #selector(W.deleteBlock(_:)), "e", [.command, .shift]),
            .separator(),
            {
                let i = NSMenuItem(title: "Copy As", action: nil, keyEquivalent: "")
                i.submenu = copyAsMenu()
                return i
            }(),
            item("Copy Offset", #selector(W.copyOffset(_:)), "c", [.command, .option]),
            .separator(),
            item("Fill Selection…", #selector(W.fillSelection(_:)), "f", [.command, .shift]),
            item("Insert Bytes…", #selector(W.insertBytes(_:)), "i", [.command, .control]),
            .separator(),
            item("Insert Mode", #selector(W.toggleInsertMode(_:)), "i", [.command, .shift]),
            item("Lock File Size", #selector(W.toggleFixedSize(_:)), "l", [.command, .shift]),
            item("Read Only", #selector(W.toggleReadOnly(_:)), "r", [.command, .shift]),
        ]))

        // Search
        var bookmarkItems: [NSMenuItem] = []
        for i in 0...9 { bookmarkItems.append(item("Set Bookmark \(i)", #selector(W.setBookmark(_:)), "\(i)", [.command, .shift], tag: i)) }
        bookmarkItems.append(.separator())
        for i in 0...9 { bookmarkItems.append(item("Go to Bookmark \(i)", #selector(W.gotoBookmark(_:)), "\(i)", [.command], tag: i)) }
        bookmarkItems.append(.separator())
        bookmarkItems.append(item("Remove All Bookmarks", #selector(W.clearBookmarks(_:))))
        main.addItem(submenu("Search", [
            item("Find…", #selector(W.showFind(_:)), "f"),
            item("Find Next", #selector(W.findNext(_:)), "g"),
            item("Find Previous", #selector(W.findPrevious(_:)), "g", [.command, .shift]),
            item("Replace…", #selector(W.showReplace(_:)), "f", [.command, .option]),
            .separator(),
            item("Go To…", #selector(W.goTo(_:)), "l"),
            item("Go To Sector…", #selector(W.goToSector(_:))),
            .separator(),
            submenu("Bookmarks", bookmarkItems),
        ]))

        // View
        main.addItem(submenu("View", [
            submenu("Theme", [
                item("Classic (Light)", #selector(W.setTheme(_:)), tag: 0),
                item("Follow macOS", #selector(W.setTheme(_:)), tag: 1),
                item("Dark", #selector(W.setTheme(_:)), tag: 2),
            ]),
            submenu("Display", DisplayMode.allCases.map { item($0.title, #selector(W.setDisplayMode(_:)), tag: $0.rawValue) }),
            submenu("Bytes per Row", [4, 8, 16, 24, 32, 48, 64].map { item("\($0)", #selector(W.setBytesPerRow(_:)), tag: $0) }),
            submenu("Group Bytes", [1, 2, 4, 8, 16].map { item("\($0)", #selector(W.setGroupSize(_:)), tag: $0) }),
            submenu("Character Encoding", SingleByteCodePage.allCases.enumerated().map { item($1.displayName, #selector(W.setCodePage(_:)), tag: $0) }),
            submenu("Offset Base", OffsetRadix.allCases.map { item($0.title, #selector(W.setRadix(_:)), tag: $0.rawValue) }),
            submenu("Sector Size", [512, 2048, 4096].map { item("\($0) bytes", #selector(W.setSectorSize(_:)), tag: $0) }),
            .separator(),
            item("Show Data Inspector", #selector(W.toggleInspector(_:)), "i", [.command, .option]),
            item("Show Results", #selector(W.toggleResults(_:)), "r", [.command, .option]),
            .separator(),
            item("Bigger", #selector(W.zoomIn(_:)), "+"),
            item("Smaller", #selector(W.zoomOut(_:)), "-"),
            item("Default Size", #selector(W.zoomReset(_:))),
            .separator(),
            item("Show Tab Bar", #selector(NSWindow.toggleTabBar(_:))),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))

        // Analysis
        main.addItem(submenu("Analysis", [
            item("Checksums & Hashes…", #selector(W.showChecksums(_:)), "k", [.command, .shift]),
            item("Statistics (Byte Distribution)", #selector(W.showStatistics(_:)), "t", [.command, .shift]),
            .separator(),
            item("Compare…", #selector(W.compareDocuments(_:)), "k", [.command, .option]),
            item("Next Difference", #selector(W.nextDifference(_:)), "]", [.command, .option]),
            item("Previous Difference", #selector(W.previousDifference(_:)), "[", [.command, .option]),
        ]))

        // Tools
        main.addItem(submenu("Tools", [
            item("Split File…", #selector(AppDelegate.splitFile(_:))),
            item("Join Files…", #selector(AppDelegate.joinFiles(_:))),
            .separator(),
            item("Open Disk or Device (Read-Only)…", #selector(DeviceBrowser.showDevices(_:)), target: DeviceBrowser.shared),
            item("Open Memory Snapshot…", #selector(DeviceBrowser.openSnapshot(_:)), target: DeviceBrowser.shared),
        ]))

        // Window
        let window = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Show Previous Tab", #selector(NSWindow.selectPreviousTab(_:)), "[", [.command, .shift]),
            item("Show Next Tab", #selector(NSWindow.selectNextTab(_:)), "]", [.command, .shift]),
            item("Merge All Windows", #selector(NSWindow.mergeAllWindows(_:))),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = window.submenu
        main.addItem(window)

        let help = submenu("Help", [
            item("Keyboard Shortcuts", #selector(AppDelegate.showShortcutHelp(_:)), "?", target: appDelegate),
        ])
        NSApp.helpMenu = help.submenu
        main.addItem(help)
        return main
    }

    static func copyAsMenu() -> NSMenu {
        let m = NSMenu(title: "Copy As")
        m.addItem(item("Hex Values", #selector(W.copyAsHex(_:))))
        m.addItem(item("Text", #selector(W.copyAsText(_:))))
        m.addItem(item("Offset", #selector(W.copyOffset(_:))))
        m.addItem(.separator())
        for (i, l) in CodeLanguage.allCases.enumerated() { m.addItem(item(l.displayName, #selector(W.copyAsCode(_:)), tag: i)) }
        m.addItem(.separator())
        for (i, f) in DumpFormat.allCases.enumerated() { m.addItem(item("Formatted \(f.displayName)", #selector(W.copyAsFormatted(_:)), tag: i)) }
        return m
    }

    private static func servicesItem() -> NSMenuItem {
        let i = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let m = NSMenu(title: "Services")
        i.submenu = m
        NSApp.servicesMenu = m
        return i
    }

    private static func recentItem() -> NSMenuItem {
        let i = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let m = NSMenu(title: "Open Recent")
        m.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        i.submenu = m
        m.perform(NSSelectorFromString("_setMenuName:"), with: "NSRecentDocumentsMenu")
        return i
    }
}

enum ShortcutReference {
    static let text = """
    Hexomen keyboard shortcuts
    ===========================

    Files
      ⌘N  New            ⌘O  Open           ⌘S  Save
      ⇧⌘S Save As        ⌥⌘S Save All       ⌘W  Close
      ⌘P  Print          ⇧⌘P Page Setup

    Editing
      0–9 A–F          Type a nibble in the hex pane (first digit previews, second commits)
      Esc              Abandon a pending nibble / return focus to the grid
      Tab / ⇧Tab       Switch between hex and text pane at the same offset
      ⇧⌘I              Toggle insert / overwrite mode (also the Insert/Help key)
      ⌫ / ⌦            Delete selection; in insert mode delete the byte before / at the caret
      ⌘Z / ⇧⌘Z         Undo / Redo
      ⌘X ⌘C            Cut, Copy (raw bytes + hex or text)
      ⌘V               Paste Insert (splice at caret or replace selection)
      ⌘B               Paste Write (overwrite from caret / lowest selected offset)
      ⌥⌘C              Copy offset
      ⇧⌘F              Fill selection with a pattern
      ⌃⌘I              Insert bytes
      ⇧⌘L              Lock file size (fixed-size mode)
      ⇧⌘R              Read-only

    Navigation & selection
      ← → ↑ ↓          Move by byte / row (⇧ extends the selection)
      ⌥← ⌥→            Move by nibble in the hex pane
      Home / End       Start / end of row (⌘← ⌘→ too)
      ⌘Home ⌘End       Start / end of document (⌘↑ ⌘↓ too)
      Page Up / Down   Move one screen, keeping the column
      ⌘L               Go To offset (hex, decimal, octal; +/− relative; “end-…” from EOF)
      ⌘E               Select Block (by offsets or by size, e.g. 0 + 128 KB)
      ⇧⌘E              Delete Block (same, removes the range in one undo step)
      ⌘A               Select all
      ⇧⌘0…9            Set / clear bookmark 0…9 at the caret
      ⌘0…9             Go to bookmark 0…9

    Search
      ⌘F               Find (Text, Hex, Integer, Floating point)
      ⌘G / ⇧⌘G         Find next / previous
      ⌥⌘F              Replace

    View
      ⌥⌘I              Show / hide Data Inspector
      ⌥⌘R              Show / hide results
      ⌘+ / ⌘−          Bigger / smaller text
      ⇧⌘[ / ⇧⌘]        Previous / next tab

    Analysis
      ⇧⌘K              Checksums and hashes
      ⇧⌘T              Statistics (byte distribution)
      ⌥⌘K              Compare documents
      ⌥⌘] / ⌥⌘[        Next / previous difference
    """
}
