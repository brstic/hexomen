import AppKit
import SwiftUI
import HexomenCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settingsWindow: NSWindow?
    private var helpWindow: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = HexDocumentController() // becomes the shared document controller
        NSApp.mainMenu = MainMenu.build()
        NSWindow.allowsAutomaticWindowTabbing = true
        UserDefaults.standard.register(defaults: Preferences.defaults)
        _ = try? ConverterRegistry.load(plugin: ExampleBitCountPlugin.self)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DebugAutomation.applyEarly()
        if Benchmark.runIfRequested() { return }
        DebugAutomation.runAfterLaunch()
        let args = ProcessInfo.processInfo.arguments
        // UI tests: open a given fixture.
        if let path = DebugAutomation.value("-importHex") { importAddressed(url: URL(fileURLWithPath: path), format: "Intel HEX", policy: .fail) }
        if let path = DebugAutomation.value("-importSRec") { importAddressed(url: URL(fileURLWithPath: path), format: "Motorola S-record", policy: .fail) }
        if let path = DebugAutomation.value("-openSnapshot") { DeviceBrowser.openSnapshot(url: URL(fileURLWithPath: path)) }
        if let i = args.firstIndex(of: "-openFile"), i + 1 < args.count {
            NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: args[i + 1]), display: true) { _, _, err in
                if let err { NSApp.presentError(err) }
            }
        }
    }

    /// Values of "-key value" launch arguments (e.g. `-dumpState /path/st.txt`). AppKit may hand them to us as
    /// files to open; they are options, not documents, so they are ignored. `-openFile` is handled separately.
    private lazy var argumentValues: Set<String> = {
        let a = CommandLine.arguments
        let cwd = FileManager.default.currentDirectoryPath
        var out = Set<String>()
        for (i, x) in a.enumerated() where x.hasPrefix("-") && i + 1 < a.count {
            let v = a[i + 1]
            out.insert(v)
            // AppKit turns relative values into paths under the current directory.
            out.insert(URL(fileURLWithPath: v, relativeTo: URL(fileURLWithPath: cwd)).standardizedFileURL.path)
            out.insert(URL(fileURLWithPath: v).standardizedFileURL.path)
        }
        return out
    }()

    private func isLaunchArgumentValue(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        if argumentValues.contains(p) || argumentValues.contains(url.path) || argumentValues.contains(url.absoluteString) { return true }
        // A command-line value that is not an existing file is never a document.
        return !FileManager.default.fileExists(atPath: p) && CommandLine.arguments.contains(url.lastPathComponent)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if isLaunchArgumentValue(url) { NSLog("Hexomen: ignoring launch argument value %@", url.path); continue }
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, err in
                guard let err else { return }
                if HeadlessTesting.isOn { NSLog("Hexomen: open failed (not shown in headless mode): %@", "\(err)") }
                else { NSApp.presentError(err) }
            }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        let a = ProcessInfo.processInfo.arguments
        return !(a.contains("-benchmarkFile") || a.contains("-openFile") || a.contains("-importHex") || a.contains("-importSRec") || a.contains("-openSnapshot"))
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Settings"
            w.styleMask = [.titled, .closable]
            w.setFrameAutosaveName("Settings")
            settingsWindow = w
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showShortcutHelp(_ sender: Any?) {
        if helpWindow == nil {
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 600))
            tv.isEditable = false
            tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            tv.string = ShortcutReference.text
            tv.textContainerInset = NSSize(width: 12, height: 12)
            let sv = NSScrollView(frame: tv.frame)
            sv.documentView = tv
            sv.hasVerticalScroller = true
            tv.autoresizingMask = [.width]
            let w = NSWindow(contentRect: tv.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "Hexomen Keyboard Shortcuts"
            w.contentView = sv
            w.center()
            helpWindow = w
        }
        helpWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showAbout(_ sender: Any?) {
        let credits = NSAttributedString(string: "A native binary editor for macOS.\nEngine: persistent piece tree over file-backed storage.\nInspired by the workflow of classic Windows hex editors; original code and assets.",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationName: "Hexomen"])
    }
}

/// Opens documents as tabs and creates the right document for each command.
final class HexDocumentController: NSDocumentController {
    override var defaultType: String? { "public.data" }
    override func typeForContents(of url: URL) throws -> String { "public.data" }
}

enum Preferences {
    static let bytesPerRow = "bytesPerRow"
    static let groupSize = "groupSize"
    static let codePage = "codePage"
    static let radix = "offsetRadix"
    static let fontSize = "fontSize"
    static let lowercaseHex = "lowercaseHex"
    static let lockBinSize = "lockBinSize"
    static let makeBackups = "makeBackups"
    static let inspectorVisible = "inspectorVisible"
    static let inspectorWidth = "inspectorWidth"
    static let inspectorBigEndian = "inspectorBigEndian"
    static let inspectorHex = "inspectorHex"
    static let theme = "theme" // "classic" (light, default), "system", "dark"

    static var windowAppearance: NSAppearance? {
        switch UserDefaults.standard.string(forKey: theme) ?? "classic" {
        case "system": return nil
        case "dark": return NSAppearance(named: .darkAqua)
        default: return NSAppearance(named: .aqua)
        }
    }

    static var defaults: [String: Any] {
        [bytesPerRow: 16, groupSize: 1, codePage: SingleByteCodePage.windows1252.rawValue, radix: 16, fontSize: 13.0,
         lowercaseHex: false, lockBinSize: false, makeBackups: false, inspectorVisible: true, inspectorWidth: 275.0,
         inspectorBigEndian: false, inspectorHex: false, theme: "classic"]
    }

    static func viewOptions() -> ViewOptions {
        let d = UserDefaults.standard
        var o = ViewOptions()
        o.bytesPerRow = max(1, min(256, d.integer(forKey: bytesPerRow)))
        o.groupSize = max(1, d.integer(forKey: groupSize))
        o.codePage = SingleByteCodePage(rawValue: d.string(forKey: codePage) ?? "") ?? .windows1252
        o.radix = OffsetRadix(rawValue: d.integer(forKey: radix)) ?? .hex
        o.fontSize = CGFloat(max(8, min(36, d.double(forKey: fontSize))))
        o.uppercaseHex = !d.bool(forKey: lowercaseHex)
        return o
    }
}

struct SettingsView: View {
    @AppStorage(Preferences.bytesPerRow) var bytesPerRow = 16
    @AppStorage(Preferences.groupSize) var groupSize = 1
    @AppStorage(Preferences.codePage) var codePage = SingleByteCodePage.windows1252.rawValue
    @AppStorage(Preferences.radix) var radix = 16
    @AppStorage(Preferences.fontSize) var fontSize = 13.0
    @AppStorage(Preferences.lowercaseHex) var lowercaseHex = false
    @AppStorage(Preferences.lockBinSize) var lockBinSize = false
    @AppStorage(Preferences.makeBackups) var makeBackups = false
    @AppStorage(Preferences.theme) var theme = "classic"

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $theme) {
                    Text("Classic (light, easy to read)").tag("classic")
                    Text("Follow macOS").tag("system")
                    Text("Dark").tag("dark")
                }
                .onChange(of: theme) { _, _ in
                    for w in NSApp.windows where w.windowController is DocumentWindowController { w.appearance = Preferences.windowAppearance }
                }
            }
            Section("New documents") {
                Picker("Bytes per row", selection: $bytesPerRow) { ForEach([8, 16, 24, 32, 48, 64], id: \.self) { Text("\($0)") } }
                Picker("Group bytes by", selection: $groupSize) { ForEach([1, 2, 4, 8, 16], id: \.self) { Text("\($0)") } }
                Picker("Character encoding", selection: $codePage) { ForEach(SingleByteCodePage.allCases, id: \.rawValue) { Text($0.displayName).tag($0.rawValue) } }
                Picker("Offset base", selection: $radix) { Text("Hexadecimal").tag(16); Text("Decimal").tag(10); Text("Octal").tag(8) }
                Stepper("Font size: \(Int(fontSize)) pt", value: $fontSize, in: 9...32, step: 1)
                Toggle("Lowercase hex digits", isOn: $lowercaseHex)
            }
            Section("Editing and saving") {
                Toggle("Lock file size for .bin files by default", isOn: $lockBinSize)
                Toggle("Keep a .bak copy of the previous version when saving", isOn: $makeBackups)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .padding()
    }
}
