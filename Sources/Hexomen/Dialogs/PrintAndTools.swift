import AppKit
import HexomenCore

// MARK: Printing

/// Paginated print view: renders only the rows of the page being printed, repeats the title and the
/// column heading on every page, and supports printing the selection or the whole document.
final class HexPrintView: NSView {
    weak var document: HexDocument?
    var range: Range<Int64>
    let fullRange: Range<Int64>
    let selectionRange: Range<Int64>?
    var includeText = true
    private let font = NSFont.monospacedSystemFont(ofSize: 8.5, weight: .regular)
    private let bold = NSFont.monospacedSystemFont(ofSize: 8.5, weight: .bold)
    private var lineH: CGFloat { ceil(font.ascender - font.descender + 2) }
    private let headerLines: CGFloat = 3
    private var pageSize: NSSize
    private var bpr: Int { document?.editor.options.bytesPerRow ?? 16 }

    init(document: HexDocument, range: Range<Int64>, printInfo: NSPrintInfo) {
        self.document = document
        fullRange = 0..<document.model.length
        selectionRange = range == fullRange ? nil : range
        self.range = range
        let p = printInfo.paperSize
        pageSize = NSSize(width: p.width - printInfo.leftMargin - printInfo.rightMargin, height: p.height - printInfo.topMargin - printInfo.bottomMargin)
        super.init(frame: NSRect(origin: .zero, size: pageSize))
        updateFrame()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    var rowsPerPage: Int { max(1, Int((pageSize.height - headerLines * lineH) / lineH)) }
    var totalRows: Int64 { max(1, (range.length + Int64(bpr) - 1) / Int64(bpr)) }
    var pageCount: Int { Int((totalRows + Int64(rowsPerPage) - 1) / Int64(rowsPerPage)) }

    func updateFrame() { setFrameSize(NSSize(width: pageSize.width, height: pageSize.height * CGFloat(pageCount))) }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: pageCount)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(page - 1) * pageSize.height, width: pageSize.width, height: pageSize.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let doc = document else { return }
        let page = Int(dirtyRect.minY / pageSize.height)
        let top = CGFloat(page) * pageSize.height
        let e = doc.editor!
        let digits = e.addressDigits
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let ab: [NSAttributedString.Key: Any] = [.font: bold, .foregroundColor: NSColor.black]
        let title = "\(doc.displayName ?? "") — \(selectionRange != nil ? "selection " : "")\(e.formatOffset(range.lowerBound))–\(range.isEmpty ? "" : e.formatOffset(range.upperBound - 1)) — page \(page + 1) of \(pageCount)"
        (title as NSString).draw(at: NSPoint(x: 0, y: top), withAttributes: ab)
        var header = "Offset(\(e.options.radix.short))".padding(toLength: max(digits, 9), withPad: " ", startingAt: 0) + " "
        header += (0..<bpr).map { String(format: "%02X", $0 % 256) }.joined(separator: " ")
        if includeText { header += "  Decoded text" }
        (header as NSString).draw(at: NSPoint(x: 0, y: top + lineH * 1.5), withAttributes: ab)
        let firstRow = Int64(page) * Int64(rowsPerPage)
        let cp = e.options.codePage
        for i in 0..<rowsPerPage {
            let row = firstRow + Int64(i)
            let start = range.lowerBound + row * Int64(bpr)
            guard start < range.upperBound else { break }
            let end = min(range.upperBound, start + Int64(bpr))
            guard let bytes = try? doc.model.table.bytes(start..<end) else { continue }
            var line = e.formatOffset(start).padding(toLength: max(digits, 9), withPad: " ", startingAt: 0) + " "
            var hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            hex += String(repeating: " ", count: max(0, bpr * 3 - 1 - hex.count))
            line += hex
            if includeText { line += "  " + String(bytes.map { cp.decode($0) ?? "." }) }
            (line as NSString).draw(at: NSPoint(x: 0, y: top + headerLines * lineH + CGFloat(i) * lineH), withAttributes: a)
        }
    }
}

final class PrintAccessoryController: NSViewController, NSPrintPanelAccessorizing {
    let printView: HexPrintView
    private let scope = NSPopUpButton()
    private let text = NSButton(checkboxWithTitle: "Include decoded text", target: nil, action: nil)

    init(view: HexPrintView) {
        printView = view
        super.init(nibName: nil, bundle: nil)
        title = "Hexomen"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        scope.addItems(withTitles: ["Entire document", "Selection"])
        scope.selectItem(at: printView.selectionRange == nil ? 0 : 1)
        if printView.selectionRange == nil { scope.item(at: 1)?.isEnabled = false; scope.autoenablesItems = false }
        scope.target = self; scope.action = #selector(changed)
        text.state = .on
        text.target = self; text.action = #selector(changed)
        let g = NSGridView(views: [[NSTextField(labelWithString: "Print:"), scope], [NSGridCell.emptyContentView, text]])
        g.rowSpacing = 8
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 80))
        g.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(g)
        NSLayoutConstraint.activate([g.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20), g.topAnchor.constraint(equalTo: v.topAnchor, constant: 12)])
        view = v
    }

    @objc private func changed() {
        willChangeValue(forKey: "localizedSummaryItems")
        printView.range = scope.indexOfSelectedItem == 1 ? (printView.selectionRange ?? printView.fullRange) : printView.fullRange
        printView.includeText = text.state == .on
        printView.updateFrame()
        didChangeValue(forKey: "localizedSummaryItems")
    }

    func localizedSummaryItems() -> [[NSPrintPanel.AccessorySummaryKey: String]] {
        [[.itemName: "Range", .itemDescription: scope.titleOfSelectedItem ?? ""], [.itemName: "Pages", .itemDescription: "\(printView.pageCount)"]]
    }

    func keyPathsForValuesAffectingPreview() -> Set<String> { ["localizedSummaryItems"] }
}

// MARK: Devices and snapshots

/// Read-only browsing of disks the OS lets this user open, and offline memory snapshots.
final class DeviceBrowser: NSObject {
    static let shared = DeviceBrowser()

    struct Device { var id: String; var size: Int64; var name: String }

    static func listDevices() -> [Device] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = ["list", "-plist"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let all = plist["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }
        var out: [Device] = []
        for d in all {
            if let id = d["DeviceIdentifier"] as? String { out.append(Device(id: id, size: (d["Size"] as? NSNumber)?.int64Value ?? 0, name: d["Content"] as? String ?? "")) }
            for part in d["Partitions"] as? [[String: Any]] ?? [] {
                if let id = part["DeviceIdentifier"] as? String {
                    out.append(Device(id: id, size: (part["Size"] as? NSNumber)?.int64Value ?? 0, name: (part["VolumeName"] as? String) ?? (part["Content"] as? String) ?? ""))
                }
            }
        }
        return out
    }

    @objc func showDevices(_ sender: Any?) {
        let devices = DeviceBrowser.listDevices()
        let f = FormSheet(title: "Open Disk or Device (Read-Only)", okTitle: "Open", width: 480)
        let items = devices.map { "/dev/r\($0.id) — \(ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file)) \($0.name)" }
        f.popup("dev", label: "Device:", items: items.isEmpty ? ["No devices found"] : items)
        f.note("Devices open read-only. macOS normally requires administrator rights for raw disk access; if access is denied, image the disk (e.g. with dd) and open the image file, which is fully editable.")
        f.run(on: NSApp.keyWindow, validate: {
            guard !devices.isEmpty else { return "No devices are available." }
            let path = "/dev/r" + devices[f.index("dev")].id
            let fd = open(path, O_RDONLY)
            if fd < 0 { return "macOS did not allow read access to \(path) (\(String(cString: strerror(errno)))). Raw devices need administrator rights; use a disk image instead." }
            close(fd)
            return nil
        }, commit: {
            let url = URL(fileURLWithPath: "/dev/r" + devices[f.index("dev")].id)
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, e in if let e { NSApp.presentError(e) } }
        })
    }

    @objc func openSnapshot(_ sender: Any?) {
        let p = NSOpenPanel()
        p.message = "Choose a memory snapshot (Mach-O or ELF core file)"
        guard p.runModal() == .OK, let url = p.url else { return }
        DeviceBrowser.openSnapshot(url: url)
    }

    static func openSnapshot(url: URL) {
        do {
            let src = try FileByteSource(url: url)
            let (format, regions) = try MemorySnapshot.regions(of: PieceTable(source: src))
            guard regions.contains(where: { $0.fileLength > 0 }) else { throw SnapshotError.malformed("no regions with data") }
            let doc = HexDocument.makeSnapshot(source: src, regions: regions, name: "\(url.lastPathComponent) (\(format), \(regions.count) regions)")
            NSDocumentController.shared.addDocument(doc)
            doc.makeWindowControllers()
            doc.showWindows()
        } catch {
            let a = NSAlert(); a.messageText = "The snapshot could not be opened."
            a.informativeText = userMessage(error)
            a.runModal()
        }
    }
}

// MARK: App-level tools (work without an open document)

extension AppDelegate {
    @objc func importIntelHex(_ sender: Any?) { importAddressed(format: "Intel HEX", exts: ["hex", "ihx", "ihex", "h86", "mcs"]) }
    @objc func importSRecord(_ sender: Any?) { importAddressed(format: "Motorola S-record", exts: ["s19", "s28", "s37", "srec", "mot", "s", "sx"]) }

    private func importAddressed(format: String, exts: [String]) {
        let p = NSOpenPanel()
        p.message = "Import \(format)"
        guard p.runModal() == .OK, let url = p.url else { return }
        importAddressed(url: url, format: format, policy: .fail)
    }

    func importAddressed(url: URL, format: String, policy: ConflictPolicy) {
        do {
            let src = try FileByteSource(url: url)
            let reader = PieceTable(source: src)
            let result = format == "Intel HEX" ? try IntelHex.parse(reader: reader, policy: policy) : try SRecord.parse(reader: reader, policy: policy)
            let doc = HexDocument.makeAddressed(image: result.image, name: "\(url.lastPathComponent) (\(format))", format: format)
            NSDocumentController.shared.addDocument(doc)
            doc.makeWindowControllers()
            doc.showWindows()
            let warnings = result.issues.count
            if warnings > 0 { (doc.windowControllers.first as? DocumentWindowController)?.statusBar.showMessage("Imported with \(warnings) warning(s): \(result.issues.first!.description)") }
        } catch let e as AddressConflictError {
            let a = NSAlert()
            a.messageText = "The file defines \(e.totalCount) byte(s) twice with different values."
            a.informativeText = e.description
            a.addButton(withTitle: "Keep First"); a.addButton(withTitle: "Keep Last"); a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn: importAddressed(url: url, format: format, policy: .keepFirst)
            case .alertSecondButtonReturn: importAddressed(url: url, format: format, policy: .keepLast)
            default: break
            }
        } catch {
            let a = NSAlert(); a.messageText = "The \(format) file could not be imported."
            a.informativeText = userMessage(error)
            a.runModal()
        }
    }

    @objc func splitFile(_ sender: Any?) {
        let open = NSOpenPanel()
        open.message = "Choose the file to split"
        guard open.runModal() == .OK, let src = open.url else { return }
        let f = FormSheet(title: "Split “\(src.lastPathComponent)”", okTitle: "Split…")
        f.text("size", label: "Part size:", value: "1")
        f.popup("unit", label: "Unit:", items: ["bytes", "KiB", "MiB", "GiB"], selected: 2)
        let info = f.note("")
        let total = (try? FileManager.default.attributesOfItem(atPath: src.path)[.size] as? Int64) ?? 0
        var part: Int64 = 0
        let update = {
            let mult: Int64 = [1, 1024, 1 << 20, 1 << 30][f.index("unit")]
            if let v = Int64(f.string("size")), v > 0 { part = v * mult; info.stringValue = "\((total + part - 1) / part) parts named \(src.lastPathComponent).001, .002, …" }
            else { part = 0; info.stringValue = "Enter a positive size." }
        }
        f.run(on: nil, onChange: update, validate: { part > 0 ? nil : "Enter a positive part size." }, commit: {
            let dirPanel = NSOpenPanel()
            dirPanel.canChooseDirectories = true; dirPanel.canChooseFiles = false; dirPanel.canCreateDirectories = true
            dirPanel.message = "Choose the folder for the parts"
            dirPanel.directoryURL = src.deletingLastPathComponent()
            guard dirPanel.runModal() == .OK, let dir = dirPanel.url else { return }
            do {
                let plan = try SplitPlan.make(totalSize: total, partSize: part, outputDirectory: dir, baseName: src.lastPathComponent)
                let reader = PieceTable(source: try FileByteSource(url: src, pageSize: 1 << 20, maxPages: 4))
                self.runToolJob(title: "Splitting \(src.lastPathComponent)") { c, p in try plan.execute(reader: reader, cancel: c, progress: p); return "Created \(plan.outputs.count) parts in \(dir.lastPathComponent)." }
            } catch { self.presentToolError(error) }
        })
    }

    @objc func joinFiles(_ sender: Any?) {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true
        open.message = "Choose the files to join (you can reorder them next)"
        guard open.runModal() == .OK, !open.urls.isEmpty else { return }
        JoinOrderSheet.run(urls: open.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) { ordered in
            let save = NSSavePanel()
            save.nameFieldStringValue = ordered.first.map { $0.deletingPathExtension().lastPathComponent } ?? "joined.bin"
            save.message = "Save the joined file"
            guard save.runModal() == .OK, let out = save.url else { return }
            do {
                let plan = try JoinPlan.make(inputs: ordered, output: out)
                self.runToolJob(title: "Joining \(ordered.count) files") { c, p in try plan.execute(cancel: c, progress: p); return "Joined \(ordered.count) files into \(out.lastPathComponent) (\(plan.totalSize) bytes)." }
            } catch { self.presentToolError(error) }
        }
    }

    private func runToolJob(title: String, _ work: @escaping (CancellationToken, @escaping (Int64, Int64) -> Void) throws -> String) {
        let panel = ToolProgressPanel(title: title)
        JobRunner.run(title: title, owner: nil, work: { c, p in
            panel.token = c
            return try work(c) { d, t in DispatchQueue.main.async { panel.update(d, t) } }
        }) { r in
            panel.close()
            switch r {
            case let .success(msg): let a = NSAlert(); a.messageText = msg; a.runModal()
            case let .failure(e): self.presentToolError(e)
            }
        }
    }

    func presentToolError(_ e: Error) {
        let a = NSAlert(); a.messageText = "The operation could not be completed."
        a.informativeText = userMessage(e)
        a.runModal()
    }
}

/// Small floating progress window for app-level tools.
final class ToolProgressPanel {
    let window: NSPanel
    private let bar = NSProgressIndicator()
    var token: CancellationToken?
    private var cancelTarget: CancelTarget!

    final class CancelTarget: NSObject { weak var owner: ToolProgressPanel?; @objc func cancel() { owner?.token?.cancel() } }

    init(title: String) {
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = title
        bar.isIndeterminate = false; bar.minValue = 0; bar.maxValue = 1
        cancelTarget = CancelTarget(); cancelTarget.owner = self
        let cancel = NSButton(title: "Cancel", target: cancelTarget, action: #selector(CancelTarget.cancel))
        let stack = NSStackView(views: [NSTextField(labelWithString: title + "…"), bar, cancel])
        stack.orientation = .vertical; stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        bar.widthAnchor.constraint(equalToConstant: 340).isActive = true
        window.contentView = stack
        window.center()
        window.makeKeyAndOrderFront(nil)
    }
    func update(_ d: Int64, _ t: Int64) { bar.doubleValue = t > 0 ? Double(d) / Double(t) : 0 }
    func close() { window.orderOut(nil) }
}

/// Shows the join inputs in a reorderable list.
enum JoinOrderSheet {
    final class Model: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var urls: [URL]
        init(_ u: [URL]) { urls = u }
        func numberOfRows(in tableView: NSTableView) -> Int { urls.count }
        func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
            let size = (try? FileManager.default.attributesOfItem(atPath: urls[row].path)[.size] as? Int64) ?? 0
            return "\(row + 1). \(urls[row].lastPathComponent) — \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
        }
        @objc func up(_ t: NSTableView) { move(t, -1) }
        @objc func down(_ t: NSTableView) { move(t, 1) }
        func move(_ t: NSTableView, _ d: Int) {
            let i = t.selectedRow
            guard i >= 0, i + d >= 0, i + d < urls.count else { return }
            urls.swapAt(i, i + d); t.reloadData(); t.selectRowIndexes([i + d], byExtendingSelection: false)
        }
    }

    final class Buttons: NSObject {
        let model: Model; let table: NSTableView
        init(_ m: Model, _ t: NSTableView) { model = m; table = t }
        @objc func up() { model.move(table, -1) }
        @objc func down() { model.move(table, 1) }
    }

    static func run(urls: [URL], completion: @escaping ([URL]) -> Void) {
        let model = Model(urls)
        let table = NSTableView()
        let col = NSTableColumn(identifier: .init("f")); col.title = "Files in join order"; col.width = 380
        table.addTableColumn(col)
        table.dataSource = model; table.delegate = model
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        scroll.widthAnchor.constraint(equalToConstant: 400).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 200).isActive = true
        let buttons = Buttons(model, table)
        let up = NSButton(title: "Move Up", target: buttons, action: #selector(Buttons.up))
        let down = NSButton(title: "Move Down", target: buttons, action: #selector(Buttons.down))
        let f = FormSheet(title: "Join Files", okTitle: "Join…", width: 520)
        f.custom("Order:", scroll)
        f.custom("", NSStackView(views: [up, down]))
        objc_setAssociatedObject(f, "buttons", buttons, .OBJC_ASSOCIATION_RETAIN)
        f.run(on: nil, validate: { nil }, commit: { completion(model.urls) })
    }
}
