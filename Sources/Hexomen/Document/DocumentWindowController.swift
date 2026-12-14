import AppKit
import UniformTypeIdentifiers
import HexomenCore

extension NSToolbarItem.Identifier {
    static let newDoc = Self("new"), openDoc = Self("open"), saveDoc = Self("save")
    static let bytesPerRow = Self("bytesPerRow"), encoding = Self("encoding"), radix = Self("radix"), inspector = Self("inspector")
    static let find = Self("find")
}

final class DocumentWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSSplitViewDelegate, NSMenuItemValidation {
    let hexView = HexEditorView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
    let inspector = InspectorPanel(frame: NSRect(x: 0, y: 0, width: 275, height: 600))
    let results = ResultsPanel(frame: NSRect(x: 0, y: 0, width: 900, height: 200))
    let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 900, height: 24))
    private let mainSplit = NSSplitView()
    private let leftSplit = NSSplitView()
    private var bprPopup = NSPopUpButton(), encodingPopup = NSPopUpButton(), radixPopup = NSPopUpButton()
    private var lastSearchNeedle: SearchNeedle?
    var compareDiffs: [DiffRange] = []
    weak var compareOther: HexDocument?
    private var didInitialLayout = false

    private unowned let hexDocument: HexDocument
    var doc: HexDocument { hexDocument }
    var editor: EditorController { doc.editor }

    init(document: HexDocument) {
        let w = DocumentWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.tabbingMode = .preferred
        w.tabbingIdentifier = "HexomenDocument"
        w.minSize = NSSize(width: 640, height: 360)
        w.appearance = Preferences.windowAppearance
        if HeadlessTesting.isOn { w.ignoresMouseEvents = true; w.tabbingMode = .disallowed; w.setFrameOrigin(.zero) }
        w.titlebarSeparatorStyle = .line
        hexDocument = document
        super.init(window: w)
        w.delegate = self
        if !HeadlessTesting.isOn { w.setFrameAutosaveName("HexomenDocumentWindow") }
        if w.frame.width < 700 { w.setContentSize(NSSize(width: 1280, height: 760)); w.center() }
        buildLayout()
        buildToolbar()
        connect()
        // Apply the saved inspector width once the window has its real size (also when opened in the background).
        DispatchQueue.main.async { [weak self] in self?.window?.layoutIfNeeded(); self?.applyInspectorWidth() }
        dumpLayersIfRequested()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private func buildLayout() {
        guard let window else { return }
        leftSplit.isVertical = false
        leftSplit.dividerStyle = .thin
        leftSplit.addArrangedSubview(hexView)
        leftSplit.addArrangedSubview(results)
        leftSplit.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        leftSplit.setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        results.isHidden = true
        mainSplit.isVertical = true
        // A real, easy-to-grab divider (the 1 pt line sat next to the grid's scroller and was hard to hit).
        mainSplit.dividerStyle = .paneSplitter
        mainSplit.addArrangedSubview(leftSplit)
        mainSplit.addArrangedSubview(inspector)
        mainSplit.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        mainSplit.setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        mainSplit.delegate = self
        inspector.isHidden = !UserDefaults.standard.bool(forKey: Preferences.inspectorVisible)
        let content = FileDropView(frame: .zero)
        for v in [mainSplit, statusBar] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        NSLayoutConstraint.activate([
            mainSplit.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            mainSplit.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            mainSplit.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            mainSplit.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 24),
            hexView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            results.heightAnchor.constraint(greaterThanOrEqualToConstant: 90),
        ])
        window.contentView = content
        window.initialFirstResponder = hexView
    }

    override func windowDidLoad() { super.windowDidLoad() }

    /// Diagnostics: `HX_DEBUG_LAYERS=<file>` writes the view/layer tree 2 s after the window opens.
    private func dumpLayersIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["HX_DEBUG_LAYERS"], let root = window?.contentView?.superview else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            var out = ""
            func walk(_ v: NSView, _ d: Int) {
                let l = v.layer
                out += String(repeating: "  ", count: d) + "\(type(of: v)) frame=\(v.frame) hidden=\(v.isHidden) alpha=\(v.alphaValue) wantsLayer=\(v.wantsLayer)"
                out += " layer=\(l.map { "\(type(of: $0)) hidden=\($0.isHidden) opacity=\($0.opacity) frame=\($0.frame) contents=\($0.contents != nil)" } ?? "nil")\n"
                for c in v.subviews { walk(c, d + 1) }
            }
            walk(root, 0)
            try? out.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    func windowDidBecomeMain(_ notification: Notification) {
        if !didInitialLayout {
            didInitialLayout = true
            applyInspectorWidth()
            window?.makeFirstResponder(hexView)
        }
        doc.checkExternalChange()
    }

    /// Inspector width: 200–500 pt, and the grid always keeps at least 400 pt.
    static func clampInspector(_ w: CGFloat, total: CGFloat) -> CGFloat {
        let maxW = max(200, min(420, total - 400))
        return min(max(w.isFinite && w > 0 ? w : 275, 200), maxW)
    }

    func applyInspectorWidth() {
        guard !inspector.isHidden, mainSplit.bounds.width > 0 else { return }
        let w = Self.clampInspector(CGFloat(UserDefaults.standard.double(forKey: Preferences.inspectorWidth)), total: mainSplit.bounds.width)
        mainSplit.setPosition(mainSplit.bounds.width - w - mainSplit.dividerThickness, ofDividerAt: 0)
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        // Apply after the window has its final (restored) frame.
        DispatchQueue.main.async { [weak self] in
            self?.window?.layoutIfNeeded()
            self?.applyInspectorWidth()
            self?.didInitialLayout = true
        }
    }

    func windowDidResize(_ notification: Notification) {
        // Keep the inspector within its limits when the window shrinks.
        if !inspector.isHidden, inspector.frame.width > Self.clampInspector(inspector.frame.width, total: mainSplit.bounds.width) { applyInspectorWidth() }
    }

    // Inspector width limits are enforced here rather than with required constraints, which fought the divider.
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        splitView === mainSplit ? max(proposed, max(400, splitView.bounds.width - 500 - splitView.dividerThickness)) : proposed
    }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        splitView === mainSplit ? min(proposed, splitView.bounds.width - 200 - splitView.dividerThickness) : proposed
    }
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // Remember the width only when the user drags the divider (not when the window lays itself out).
        if notification.object as? NSSplitView === mainSplit, !inspector.isHidden, inspector.frame.width > 0, didInitialLayout,
           NSEvent.pressedMouseButtons & 1 != 0 || ProcessInfo.processInfo.arguments.contains("-script") {
            UserDefaults.standard.set(Double(Self.clampInspector(inspector.frame.width, total: mainSplit.bounds.width)), forKey: Preferences.inspectorWidth)
        }
    }

    private func connect() {
        let e = editor
        hexView.editor = e
        inspector.editor = e
        inspector.onMessage = { [weak self] in self?.statusBar.showMessage($0) }
        inspector.onReturnFocus = { [weak self] in self?.focusGrid() }
        e.onSelectionChange = { [weak self] in self?.selectionDidChange() }
        e.onLayoutChange = { [weak self] in self?.layoutDidChange() }
        e.onContentChange = { [weak self] r in self?.contentDidChange(r) }
        e.onMessage = { [weak self] in self?.statusBar.showMessage($0) }
        e.confirmExtend = { [weak self] old, new in self?.confirmExtend(old: old, new: new) ?? false }
        statusBar.onModeClick = { [weak self] in self?.toggleInsertMode(nil) }
        statusBar.onFlagsClick = { [weak self] in self?.toggleFixedSize(nil) }
        doc.model.onBookmarksChange = { [weak self] in self?.hexView.needsDisplay = true }
        results.search.onActivate = { [weak self] in self?.activateSearchResult($0) }
        results.checksums.onActivate = { [weak self] r in if let range = r.range { self?.editor.select(range: range); self?.focusGrid() } }
        results.compare.onActivate = { [weak self] r in self?.activateCompareRow(r) }
        results.stats.onActivate = { _ in }
        for t in [results.search, results.checksums, results.compare, results.stats] { t.onEscape = { [weak self] in self?.focusGrid() } }
        selectionDidChange()
    }

    func focusGrid() { window?.makeFirstResponder(hexView) }

    private func selectionDidChange() {
        if editor.inspectorHighlight != nil { editor.inspectorHighlight = nil }
        hexView.ensureCaretVisibleIfNeeded()
        hexView.selectionChanged()
        statusBar.update(editor: editor)
        inspector.refresh()
    }

    private func layoutDidChange() {
        hexView.invalidateMetrics()
        hexView.highlights = editor.inspectorHighlight.map { [$0] } ?? []
        hexView.coloredHighlights = compareDiffs.compactMap { d in
            d.leftLength == 0 ? nil : .init(range: d.leftRange, color: d.kind == .deleted ? CompareColors.deleted : CompareColors.changed)
        }
        hexView.insertionMarkers = compareDiffs.filter { $0.kind == .inserted }.map { ($0.leftOffset, CompareColors.insertedSolid) }
        statusBar.update(editor: editor)
        syncToolbar()
    }

    func contentDidChange(_ r: Range<Int64>?) {
        setDocumentEdited(doc.isDocumentEdited)
        hexView.needsDisplay = true
        hexView.needsLayout = true
        statusBar.update(editor: editor)
        inspector.refresh()
        results.search.table.reloadData()
    }


    func windowWillClose(_ notification: Notification) {
        hexView.editor?.cancelPending()
    }

    func windowDidResignKey(_ notification: Notification) { editor.cancelPending() }

    // MARK: Toolbar

    private func buildToolbar() {
        let tb = NSToolbar(identifier: "HexomenToolbar")
        tb.delegate = self
        tb.displayMode = .iconOnly
        tb.allowsUserCustomization = true
        tb.autosavesConfiguration = true
        window?.toolbar = tb
        window?.toolbarStyle = .unified
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.newDoc, .openDoc, .saveDoc, .space, .bytesPerRow, .encoding, .radix, .flexibleSpace, .find, .inspector]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        func button(_ label: String, _ symbol: String, _ action: Selector, target: AnyObject? = nil) {
            item.label = label; item.paletteLabel = label; item.toolTip = label
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.action = action
            item.target = target
            item.isBordered = true
        }
        switch id {
        case .newDoc: button("New", "doc.badge.plus", #selector(NSDocumentController.newDocument(_:)))
        case .openDoc: button("Open", "folder", #selector(NSDocumentController.openDocument(_:)))
        case .saveDoc: button("Save", "square.and.arrow.down", #selector(NSDocument.save(_:)))
        case .find: button("Find", "magnifyingglass", #selector(showFind(_:)))
        case .inspector: button("Data Inspector", "sidebar.right", #selector(toggleInspector(_:)))
        case .bytesPerRow:
            bprPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            bprPopup.addItems(withTitles: ["4", "8", "16", "24", "32", "48", "64"])
            bprPopup.target = self; bprPopup.action = #selector(toolbarBytesPerRow(_:))
            bprPopup.setAccessibilityIdentifier("bytesPerRowPopup")
            bprPopup.controlSize = .small
            item.view = bprPopup; item.label = "Bytes per Row"; item.paletteLabel = "Bytes per Row"; item.toolTip = "Bytes per row"
        case .encoding:
            encodingPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            encodingPopup.addItems(withTitles: SingleByteCodePage.allCases.map(\.displayName))
            encodingPopup.target = self; encodingPopup.action = #selector(toolbarEncoding(_:))
            encodingPopup.setAccessibilityIdentifier("encodingPopup")
            encodingPopup.controlSize = .small
            item.view = encodingPopup; item.label = "Encoding"; item.paletteLabel = "Character Encoding"; item.toolTip = "Character encoding of the text column"
        case .radix:
            radixPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            radixPopup.addItems(withTitles: ["Hex", "Decimal", "Octal"])
            radixPopup.target = self; radixPopup.action = #selector(toolbarRadix(_:))
            radixPopup.setAccessibilityIdentifier("radixPopup")
            radixPopup.controlSize = .small
            item.view = radixPopup; item.label = "Offsets"; item.paletteLabel = "Offset Base"; item.toolTip = "Offset base"
        default: return nil
        }
        item.visibilityPriority = [.bytesPerRow, .encoding, .saveDoc, .openDoc].contains(id) ? .high : .standard
        syncToolbar()
        return item
    }

    private func syncToolbar() {
        let o = editor.options
        bprPopup.selectItem(withTitle: "\(o.bytesPerRow)")
        encodingPopup.selectItem(at: SingleByteCodePage.allCases.firstIndex(of: o.codePage) ?? 0)
        radixPopup.selectItem(at: [OffsetRadix.hex, .decimal, .octal].firstIndex(of: o.radix) ?? 0)
    }

    @objc private func toolbarBytesPerRow(_ s: NSPopUpButton) { if let v = Int(s.titleOfSelectedItem ?? "") { applyBytesPerRow(v) } }
    @objc private func toolbarEncoding(_ s: NSPopUpButton) { editor.options.codePage = SingleByteCodePage.allCases[s.indexOfSelectedItem]; focusGrid() }
    @objc private func toolbarRadix(_ s: NSPopUpButton) { editor.options.radix = [OffsetRadix.hex, .decimal, .octal][s.indexOfSelectedItem]; focusGrid() }

    private func applyBytesPerRow(_ v: Int) {
        let caret = editor.caret
        editor.options.bytesPerRow = v
        if editor.options.groupSize > v { editor.options.groupSize = 1 }
        editor.moveCaret(to: caret, extend: false)
        hexView.ensureCaretVisible()
        focusGrid()
    }

    // MARK: Validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let e = editor
        let m = e.model
        let hasSel = !e.selection.isEmpty
        let writable = !m.isReadOnly
        switch item.action {
        case #selector(pasteWrite(_:)): return writable
        case #selector(fillSelection(_:)): return writable && hasSel
        case #selector(insertBytes(_:)): return writable && !m.isFixedSize
        case #selector(saveSelectionAs(_:)), #selector(copyAsHex(_:)), #selector(copyAsText(_:)), #selector(copyAsCode(_:)), #selector(copyAsFormatted(_:)): return hasSel
        case #selector(toggleInsertMode(_:)): item.state = e.mode == .insert ? .on : .off; return writable && !m.isFixedSize
        case #selector(toggleFixedSize(_:)): item.state = m.isFixedSize ? .on : .off; return doc.addressedSegments == nil
        case #selector(toggleReadOnly(_:)): item.state = m.isReadOnly ? .on : .off; return !doc.isDeviceDocument && doc.importFormatName != "Memory snapshot"
        case #selector(setTheme(_:)):
            item.state = Self.themeKeys[item.tag] == (UserDefaults.standard.string(forKey: Preferences.theme) ?? "classic") ? .on : .off
        case #selector(setDisplayMode(_:)): item.state = e.options.displayMode.rawValue == item.tag ? .on : .off
        case #selector(setBytesPerRow(_:)): item.state = e.options.bytesPerRow == item.tag ? .on : .off
        case #selector(setGroupSize(_:)): item.state = e.options.groupSize == item.tag ? .on : .off; return item.tag <= e.options.bytesPerRow
        case #selector(setCodePage(_:)): item.state = SingleByteCodePage.allCases[item.tag] == e.options.codePage ? .on : .off
        case #selector(setRadix(_:)): item.state = e.options.radix.rawValue == item.tag ? .on : .off
        case #selector(setSectorSize(_:)): item.state = e.options.sectorSize == item.tag ? .on : .off
        case #selector(toggleInspector(_:)): item.title = inspector.isHidden ? "Show Data Inspector" : "Hide Data Inspector"
        case #selector(toggleResults(_:)): item.title = results.isHidden ? "Show Results" : "Hide Results"
        case #selector(findNext(_:)), #selector(findPrevious(_:)): return SearchState.shared.last != nil
        case #selector(nextDifference(_:)), #selector(previousDifference(_:)): return !compareDiffs.isEmpty
        case #selector(gotoBookmark(_:)): return m.bookmarks[item.tag] != nil
        case #selector(exportFlattened(_:)): return doc.addressedSegments != nil
        case #selector(showReplace(_:)): return writable
        case #selector(goToSector(_:)): return doc.addressedSegments == nil
        default: break
        }
        return true
    }

    // MARK: Editing commands

    @objc func pasteWrite(_ sender: Any?) { editor.pasteWrite(); hexView.ensureCaretVisible() }

    @objc func toggleInsertMode(_ sender: Any?) {
        guard !editor.model.isFixedSize else { statusBar.showMessage("Insert mode is unavailable while the file size is locked."); NSSound.beep(); return }
        editor.mode = editor.mode == .insert ? .overwrite : .insert
    }

    @objc func toggleFixedSize(_ sender: Any?) {
        guard doc.addressedSegments == nil else { return }
        editor.model.isFixedSize.toggle()
        if editor.model.isFixedSize { editor.mode = .overwrite }
        statusBar.showMessage(editor.model.isFixedSize ? "File size locked: only in-place overwrite, equal-length paste and fill are allowed." : "File size unlocked.")
        statusBar.update(editor: editor)
    }

    @objc func toggleReadOnly(_ sender: Any?) {
        if editor.model.isReadOnly, let url = doc.fileURL, access(url.path, W_OK) != 0 {
            statusBar.showMessage("The file is not writable. Use Save As to save a copy elsewhere.")
        }
        editor.model.isReadOnly.toggle()
        statusBar.update(editor: editor)
        inspector.refresh()
    }

    private func confirmExtend(old: Int64, new: Int64) -> Bool {
        let a = NSAlert()
        a.messageText = "Extend the file?"
        a.informativeText = "Paste Write runs past the end of the file. The size changes from \(old) to \(new) bytes (+\(new - old))."
        a.addButton(withTitle: "Extend")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Expresses a byte count in the largest unit that divides it exactly ("512" + KB), for presets.
    static func bestUnit(_ n: Int64) -> (String, SizeUnit) {
        for u in [SizeUnit.gb, .mb, .kb] where n >= u.multiplier && n % u.multiplier == 0 { return ("\(n / u.multiplier)", u) }
        return ("\(n)", .bytes)
    }

    @objc func selectBlock(_ sender: Any?) {
        let e = editor
        let s = e.selection
        let len = e.length
        let radixes: [NumberParser.Radix] = [.hex, .decimal, .octal]
        let f = FormSheet(title: "Select Block", okTitle: "Select", width: 500)
        f.popup("preset", label: "Quick:", items: ["Custom", "Whole file", "First 64 KB", "First 128 KB", "First 512 KB", "First 1 MB",
                                                   "From the caret to the end", "From the start to the caret"])
        f.textWithUnit("start", label: "Start:", value: e.formatOffsetPlain(s.range.lowerBound), unitKey: "startUnit", placeholder: "0, 25F, 64k, 1 MB")
        f.popup("mode", label: "Then:", items: ["End offset (inclusive)", "Length (size)", "End offset (exclusive)"])
        f.textWithUnit("endOrLength", label: "End / length:", value: s.isEmpty ? "" : e.formatOffsetPlain(s.range.upperBound - 1),
                       unitKey: "valueUnit", placeholder: "e.g. 128 KB or 1FFFF")
        f.popup("radix", label: "Plain numbers:", items: ["Hexadecimal", "Decimal", "Octal"], selected: radixes.firstIndex(of: e.options.radix.parserRadix) ?? 0)
        let preview = f.note("")
        f.note("Sizes accept units: 128k, 128 KB, 1.5 MB, 0x20000. Example: Start 0, Then Length, 128 KB selects the first 128 KB.")
        var result: Range<Int64>?
        var lastPreset = 0
        func compute() -> Result<Range<Int64>, String> {
            let r = radixes[f.index("radix")]
            guard case let .success(start) = SizeParser.parse(f.string("start"), defaultUnit: f.unit("startUnit"), radix: r) else { return .failure("Enter a valid start (e.g. 0, 25F or 64 KB).") }
            let v: Int64
            switch SizeParser.parse(f.string("endOrLength"), defaultUnit: f.unit("valueUnit"), radix: r) {
            case let .success(x): v = x
            case let .failure(err): return .failure(err == .empty ? "Enter an end offset or a length." : err.description)
            }
            let end: Int64
            switch f.index("mode") {
            case 0:
                guard v >= start else { return .failure("The end offset must not be before the start.") }
                end = v + 1
            case 1:
                let (x, o) = start.addingReportingOverflow(v); if o { return .failure("The length is too large.") }
                end = x
            default:
                guard v >= start else { return .failure("The end offset must not be before the start.") }
                end = v
            }
            guard start <= len else { return .failure("The start is past the end of the file (\(SizeParser.describe(len))).") }
            guard end <= len else { return .failure("The block runs past the end of the file: it ends at \(SizeParser.describe(end)), the file has \(SizeParser.describe(len)).") }
            return .success(start..<end)
        }
        let update = {
            let p = f.index("preset")
            if p != lastPreset, p > 0 {
                let caret = e.caret
                let presets: [Int64?] = [nil, len, 64 << 10, 128 << 10, 512 << 10, 1 << 20, nil, nil]
                var start: Int64 = 0, length: Int64 = 0
                if p == 6 { start = caret; length = len - caret }
                else if p == 7 { start = 0; length = caret }
                else if let n = presets[p] { length = min(n, len) }
                f.set("start", e.formatOffsetPlain(start)); f.select("startUnit", 0)
                f.select("mode", 1)
                let (v, u) = Self.bestUnit(length)
                f.select("valueUnit", u.rawValue)
                f.set("endOrLength", u == .bytes ? String(length, radix: radixes[f.index("radix")].rawValue, uppercase: true) : v)
            }
            lastPreset = p
            switch compute() {
            case let .success(r):
                preview.stringValue = r.isEmpty ? "Selects nothing (caret at \(e.formatOffset(r.lowerBound)))."
                    : "Selects \(e.formatOffset(r.lowerBound))–\(e.formatOffset(r.upperBound - 1)) · \(SizeParser.describe(r.length))"
                preview.textColor = .secondaryLabelColor
            case let .failure(m):
                preview.stringValue = m; preview.textColor = .systemOrange
            }
        }
        f.run(on: window, onChange: update, validate: {
            switch compute() { case let .success(r): result = r; return nil; case let .failure(m): return m }
        }, commit: { [weak self] in
            guard let r = result, let self else { return }
            self.editor.select(range: r); self.hexView.ensureCaretVisible(); self.focusGrid()
            self.statusBar.showMessage("Selected \(SizeParser.describe(r.length)).")
        })
    }

    @objc func goTo(_ sender: Any?) {
        let e = editor
        let f = FormSheet(title: "Go To")
        f.text("offset", label: "Offset:", placeholder: "e.g. 25F, +10, -0x20, end-100")
        f.popup("origin", label: "Relative to:", items: ["Beginning", "Current position", "End of file"])
        f.popup("radix", label: "Numbers are:", items: ["Hexadecimal", "Decimal", "Octal"], selected: [NumberParser.Radix.hex, .decimal, .octal].firstIndex(of: e.options.radix.parserRadix) ?? 0)
        f.check("extend", title: "Extend selection")
        var target: Int64 = 0
        f.run(on: window, validate: {
            let r = [NumberParser.Radix.hex, .decimal, .octal][f.index("radix")]
            let origin = GoToParser.Origin(rawValue: f.index("origin")) ?? .start
            // For addressed documents an absolute value is a logical address.
            if let segs = self.doc.addressedSegments, origin == .start, !f.string("offset").hasPrefix("+"), !f.string("offset").hasPrefix("-") {
                guard let a = NumberParser.parseUnsigned(f.string("offset"), defaultRadix: r) else { return "Enter a valid address." }
                guard let s = segs.first(where: { a >= $0.address && a < $0.address + UInt64($0.length) }) else { return "Address \(String(a, radix: 16, uppercase: true))h is in a gap (no data)." }
                target = s.offset + Int64(a - s.address)
                return nil
            }
            switch GoToParser.target(f.string("offset"), radix: r, origin: origin, caret: e.caret, length: e.length) {
            case let .success(t): target = t; return nil
            case let .failure(m): return m
            }
        }, commit: { [weak self] in
            guard let self else { return }
            self.editor.moveCaret(to: target, extend: f.bool("extend"))
            self.hexView.ensureCaretVisible()
            self.focusGrid()
        })
    }

    @objc func goToSector(_ sender: Any?) {
        let e = editor
        let ss = Int64(e.options.sectorSize)
        let f = FormSheet(title: "Go To Sector")
        f.text("sector", label: "Sector (LBA):", value: "\(e.caret / ss)")
        f.text("intra", label: "Offset in sector:", value: "0")
        f.popup("radix", label: "Numbers are:", items: ["Decimal", "Hexadecimal"])
        f.note("Sector size: \(ss) bytes (View ▸ Sector Size). Total sectors: \((e.length + ss - 1) / ss).")
        var target: Int64 = 0
        f.run(on: window, validate: {
            let r: NumberParser.Radix = f.index("radix") == 0 ? .decimal : .hex
            guard let sec = NumberParser.parseOffset(f.string("sector"), defaultRadix: r) else { return "Enter a valid sector number." }
            guard let intra = NumberParser.parseOffset(f.string("intra"), defaultRadix: r), intra < ss else { return "The offset in the sector must be below \(ss)." }
            let (m, o) = sec.multipliedReportingOverflow(by: ss)
            guard !o, m + intra <= e.length else { return "That sector is past the end of the data." }
            target = m + intra
            return nil
        }, commit: { [weak self] in
            self?.editor.moveCaret(to: target, extend: false); self?.hexView.ensureCaretVisible(); self?.focusGrid()
        })
    }

    @objc func fillSelection(_ sender: Any?) {
        let e = editor
        let range = e.selection.range
        let f = FormSheet(title: "Fill Selection")
        f.text("pattern", label: "Pattern:", value: "00", placeholder: "hex bytes, e.g. DE AD")
        f.popup("kind", label: "Pattern is:", items: ["Hex bytes", "Text (\(e.options.codePage.displayName))"])
        f.note("Fills exactly \(range.length) bytes from \(e.formatOffset(range.lowerBound)); the last repetition is truncated. The file size does not change.")
        var pattern: [UInt8] = []
        f.run(on: window, validate: {
            switch self.parsePattern(f.string("pattern"), text: f.index("kind") == 1) {
            case let .success(p): pattern = p; return p.isEmpty ? "The pattern is empty." : nil
            case let .failure(m): return m
            }
        }, commit: { [weak self] in
            self?.editor.perform { try e.model.fill(range, pattern: pattern, selection: e.selection) }
        })
    }

    @objc func insertBytes(_ sender: Any?) {
        let e = editor
        guard !e.model.isReadOnly else { statusBar.showMessage("The document is read-only."); NSSound.beep(); return }
        guard !e.model.isFixedSize else { statusBar.showMessage("Lock File Size is on (⇧⌘L): inserting would change the size."); NSSound.beep(); return }
        let len = e.length
        let caret = e.selection.isEmpty ? e.caret : e.selection.range.lowerBound
        let f = FormSheet(title: "Insert Bytes", okTitle: "Insert", width: 520)
        f.popup("preset", label: "Quick:", items: ["Custom", "Double the file size", "Add 64 KB", "Add 512 KB", "Add 1 MB",
                                                   "Pad to the next 64 KB", "Pad to the next 1 MB", "Pad to the next power of two"])
        f.popup("how", label: "Mode:", items: ["Insert this amount", "Grow the file to this total size"])
        f.textWithUnit("count", label: "Amount:", value: "16", unitKey: "unit", placeholder: "e.g. 512 KB, 0x200, 1.5 MB")
        f.popup("where", label: "Position:", items: ["At the caret (\(e.formatOffset(caret)))", "At the start of the file",
                                                     "At the end of the file (append)", "At this offset:"])
        f.text("offset", label: "Offset:", value: e.formatOffsetPlain(caret), placeholder: "hex offset, or 256k")
        f.popup("fill", label: "Fill with:", items: ["Hex bytes (repeating pattern)", "Text (repeating)"])
        f.text("pattern", label: "Pattern:", value: "00", placeholder: "00, FF (erased flash), DE AD BE EF")
        let preview = f.note("")
        f.note("Amounts accept units: 512k, 512 KB, 1.5 MB, 0x80000. The bytes are added as a pattern, so even very large inserts are instant and undo in one step.")
        var plan: (at: Int64, count: Int64, pattern: [UInt8])?
        var lastPreset = 0
        func compute() -> Result<(Int64, Int64, [UInt8]), String> {
            let amount: Int64
            switch SizeParser.parse(f.string("count"), defaultUnit: f.unit("unit"), radix: .decimal) {
            case let .success(x): amount = x
            case let .failure(err): return .failure(err == .empty ? "Enter an amount (e.g. 512 KB)." : err.description)
            }
            let count: Int64
            if f.index("how") == 0 {
                guard amount > 0 else { return .failure("The amount must be greater than zero.") }
                count = amount
            } else {
                guard amount > len else { return .failure("The file already has \(SizeParser.describe(len)); enter a larger total size.") }
                count = amount - len
            }
            guard count <= Int64.max - len else { return .failure("The resulting file would be too large.") }
            let at: Int64
            switch f.index("where") {
            case 0: at = caret
            case 1: at = 0
            case 2: at = len
            default:
                guard case let .success(o) = SizeParser.parse(f.string("offset"), defaultUnit: .bytes, radix: e.options.radix.parserRadix) else { return .failure("Enter a valid offset.") }
                guard o <= len else { return .failure("The offset is past the end of the file (\(SizeParser.describe(len))).") }
                at = o
            }
            let pattern: [UInt8]
            switch self.parsePattern(f.string("pattern"), text: f.index("fill") == 1) {
            case let .success(p): if p.isEmpty { return .failure("The fill pattern is empty.") }; pattern = p
            case let .failure(m): return .failure(m)
            }
            return .success((at, count, pattern))
        }
        let update = {
            let p = f.index("preset")
            if p != lastPreset, p > 0 {
                func roundUp(_ n: Int64, _ m: Int64) -> Int64 { n % m == 0 ? n + m : (n / m + 1) * m }
                var nextPow: Int64 = 1; while nextPow <= len { nextPow <<= 1 }
                let (mode, value): (Int, Int64) = [
                    (0, len), (0, len), (0, 64 << 10), (0, 512 << 10), (0, 1 << 20),
                    (1, roundUp(len, 64 << 10)), (1, roundUp(len, 1 << 20)), (1, nextPow),
                ][p]
                f.select("how", mode)
                let (v, u) = Self.bestUnit(max(1, value))
                f.set("count", v); f.select("unit", u.rawValue)
                f.select("where", 2)   // presets append at the end of the file
            }
            lastPreset = p
            f.setEnabled("offset", f.index("where") == 3)
            switch compute() {
            case let .success((at, count, _)):
                preview.stringValue = "Inserts \(SizeParser.describe(count)) at \(e.formatOffset(at)). File size: \(SizeParser.human(len)) → \(SizeParser.describe(len + count))."
                preview.textColor = .secondaryLabelColor
            case let .failure(m):
                preview.stringValue = m; preview.textColor = .systemOrange
            }
        }
        f.run(on: window, onChange: update, validate: {
            switch compute() { case let .success(x): plan = x; return nil; case let .failure(m): return m }
        }, commit: { [weak self] in
            guard let self, let pl = plan else { return }
            let before = e.length
            self.editor.perform { try e.model.insertBytes(at: pl.at, count: pl.count, pattern: pl.pattern, selection: e.selection) }
            if e.length == before + pl.count {
                self.hexView.ensureCaretVisible()
                self.statusBar.showMessage("Inserted \(SizeParser.describe(pl.count)) at \(e.formatOffset(pl.at)) · size \(SizeParser.human(before)) → \(SizeParser.human(e.length)). ⌘Z undoes it.")
            }
        })
    }

    private func parsePattern(_ s: String, text: Bool) -> Result<[UInt8], String> {
        if text {
            var out: [UInt8] = []
            for ch in s { guard let b = editor.options.codePage.encode(ch) else { return .failure("“\(ch)” cannot be represented in \(editor.options.codePage.displayName).") }; out.append(b) }
            return .success(out)
        }
        switch NumberParser.parseHexBytes(s) { case let .success(b): return .success(b); case let .failure(e): return .failure(e.description) }
    }

    // MARK: Bookmarks

    @objc func setBookmark(_ sender: NSMenuItem) { editor.setBookmark(sender.tag); hexView.needsDisplay = true }
    @objc func gotoBookmark(_ sender: NSMenuItem) { editor.gotoBookmark(sender.tag); hexView.ensureCaretVisible() }
    @objc func clearBookmarks(_ sender: Any?) { for i in 0...9 { editor.model.setBookmark(i, at: nil) }; hexView.needsDisplay = true }

    // MARK: View commands

    @objc func setDisplayMode(_ sender: NSMenuItem) {
        editor.options.displayMode = DisplayMode(rawValue: sender.tag) ?? .both
        if editor.options.displayMode == .hexOnly { editor.pane = .hex }
        if editor.options.displayMode == .textOnly { editor.pane = .text }
    }
    static let themeKeys = ["classic", "system", "dark"]
    @objc func setTheme(_ sender: NSMenuItem) {
        UserDefaults.standard.set(Self.themeKeys[sender.tag], forKey: Preferences.theme)
        for w in NSApp.windows where w.windowController is DocumentWindowController || w.windowController is CompareWindowController {
            w.appearance = Preferences.windowAppearance
            (w.windowController as? DocumentWindowController)?.hexView.invalidateMetrics()
            (w.windowController as? DocumentWindowController)?.hexView.needsLayout = true
        }
    }
    @objc func setBytesPerRow(_ sender: NSMenuItem) { applyBytesPerRow(sender.tag) }
    @objc func setGroupSize(_ sender: NSMenuItem) { editor.options.groupSize = sender.tag }
    @objc func setCodePage(_ sender: NSMenuItem) { editor.options.codePage = SingleByteCodePage.allCases[sender.tag] }
    @objc func setRadix(_ sender: NSMenuItem) { editor.options.radix = OffsetRadix(rawValue: sender.tag) ?? .hex }
    @objc func setSectorSize(_ sender: NSMenuItem) { editor.options.sectorSize = sender.tag; statusBar.update(editor: editor) }
    @objc func zoomIn(_ sender: Any?) { editor.options.fontSize = min(36, editor.options.fontSize + 1) }
    @objc func zoomOut(_ sender: Any?) { editor.options.fontSize = max(8, editor.options.fontSize - 1) }
    @objc func zoomReset(_ sender: Any?) { editor.options.fontSize = 13 }

    @objc func toggleInspector(_ sender: Any?) {
        inspector.isHidden.toggle()
        UserDefaults.standard.set(!inspector.isHidden, forKey: Preferences.inspectorVisible)
        if !inspector.isHidden {
            applyInspectorWidth()
            inspector.refresh()
        }
    }

    @objc func toggleResults(_ sender: Any?) { setResultsVisible(results.isHidden) }

    func setResultsVisible(_ v: Bool) {
        guard v == results.isHidden else { return }
        results.isHidden = !v
        if v { leftSplit.setPosition(max(200, leftSplit.bounds.height - 220), ofDividerAt: 0) }
    }

    // MARK: Clipboard extras

    @objc func copyOffset(_ sender: Any?) {
        ClipboardService.writeText(editor.formatOffset(editor.selection.isEmpty ? editor.caret : editor.selection.range.lowerBound))
        statusBar.showMessage("Offset copied.")
    }

    @objc func copyAsHex(_ sender: Any?) {
        guard let b = try? editor.selectedBytes(limit: Int64(ExportLimits.maxBytesForPasteboard / 3)) else { return }
        ClipboardService.writeText(CopyFormats.hexString(bytes: b))
    }

    @objc func copyAsText(_ sender: Any?) {
        guard let b = try? editor.selectedBytes(limit: ExportLimits.maxBytesForPasteboard) else { return }
        let cp = editor.options.codePage
        ClipboardService.writeText(String(b.map { cp.decode($0) ?? "." }))
    }

    @objc func copyAsCode(_ sender: NSMenuItem) {
        let lang = CodeLanguage.allCases[sender.tag]
        do {
            let s = try CodeExport.render(reader: editor.model.table, range: editor.selection.range, language: lang)
            ClipboardService.writeText(s)
            statusBar.showMessage("Copied as \(lang.displayName).")
        } catch { statusBar.showMessage(userMessage(error)); NSSound.beep() }
    }

    @objc func copyAsFormatted(_ sender: NSMenuItem) {
        let fmt = DumpFormat.allCases[sender.tag]
        do {
            let s = try FormattedExport.render(reader: editor.model.table, range: editor.selection.range, format: fmt, options: dumpOptions())
            ClipboardService.writeText(s)
            statusBar.showMessage("Copied as formatted \(fmt.displayName).")
        } catch { statusBar.showMessage(userMessage(error)); NSSound.beep() }
    }

    func dumpOptions() -> DumpOptions {
        var o = DumpOptions()
        o.bytesPerRow = editor.options.bytesPerRow
        let cp = editor.options.codePage
        o.decode = { cp.decode($0) }
        o.title = doc.displayName
        o.uppercaseHex = editor.options.uppercaseHex
        o.baseAddress = editor.baseAddress
        return o
    }

    // MARK: File commands

    @objc func saveAllDocuments(_ sender: Any?) {
        for case let d as HexDocument in NSDocumentController.shared.documents where d.isDocumentEdited {
            if d.fileURL != nil { d.save(nil) } else { d.windowControllers.first?.window?.makeKeyAndOrderFront(nil); d.saveAs(nil) }
        }
    }

    @objc func saveSelectionAs(_ sender: Any?) {
        let range = editor.selection.range
        guard !range.isEmpty, let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (doc.fileURL?.deletingPathExtension().lastPathComponent ?? "selection") + "-\(editor.formatOffsetPlain(range.lowerBound)).bin"
        panel.message = "Save \(range.length) selected bytes to a new file. The open document is not changed."
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            let snap = self.editor.model.snapshot()
            JobRunner.run(title: "Saving selection", owner: self, work: { c, p in try SaveEngine.export(snap.table, range: range, to: url, cancel: c, progress: p) }) { r in
                if case let .failure(e) = r { self.present(e) } else { self.statusBar.showMessage("Saved \(range.length) bytes to \(url.lastPathComponent).") }
            }
        }
    }

    func present(_ e: Error) {
        let a = NSAlert()
        a.messageText = "The operation could not be completed."
        a.informativeText = userMessage(e)
        if let w = window { a.beginSheetModal(for: w) } else { a.runModal() }
    }

    private func savePanel(name: String, ext: String, message: String, _ done: @escaping (URL) -> Void) {
        guard let window else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = name + "." + ext
        p.message = message
        if let t = UTType(filenameExtension: ext) { p.allowedContentTypes = [t] }
        p.allowsOtherFileTypes = true
        p.beginSheetModal(for: window) { if $0 == .OK, let u = p.url { done(u) } }
    }

    private var baseName: String { doc.fileURL?.deletingPathExtension().lastPathComponent ?? doc.displayName ?? "export" }

    @objc func exportIntelHex(_ sender: Any?) {
        let f = FormSheet(title: "Export Intel HEX")
        f.popup("variant", label: "Address format:", items: IntelHex.Variant.allCases.map(\.displayName), selected: 2)
        f.text("perRecord", label: "Bytes per record:", value: "16")
        if doc.addressedSegments == nil { f.text("base", label: "Base address (hex):", value: String(editor.baseAddress, radix: 16, uppercase: true)) }
        f.check("selection", title: "Selection only", on: !editor.selection.isEmpty && doc.addressedSegments == nil)
        var image = AddressedImage(), variant = IntelHex.Variant.i32hex, per = 16
        f.run(on: window, validate: {
            guard let n = Int(f.string("perRecord")), (1...255).contains(n) else { return "Bytes per record must be 1–255." }
            per = n; variant = IntelHex.Variant.allCases[f.index("variant")]
            do {
                image = try self.imageForExport(base: f.string("base"), selectionOnly: f.bool("selection"))
                _ = try IntelHex.export(image, variant: variant, bytesPerRecord: per) // validates ranges
            } catch { return userMessage(error) }
            return nil
        }, commit: { [weak self] in
            guard let self else { return }
            self.savePanel(name: self.baseName, ext: "hex", message: "Export as Intel HEX (\(variant.displayName))") { url in
                do { try IntelHex.export(image, variant: variant, bytesPerRecord: per).write(to: url, atomically: true, encoding: .ascii); self.statusBar.showMessage("Exported \(url.lastPathComponent).") }
                catch { self.present(error) }
            }
        })
    }

    @objc func exportSRecord(_ sender: Any?) {
        let f = FormSheet(title: "Export Motorola S-record")
        f.popup("size", label: "Address size:", items: ["Automatic", "S1 (16-bit)", "S2 (24-bit)", "S3 (32-bit)"])
        f.text("perRecord", label: "Bytes per record:", value: "16")
        if doc.addressedSegments == nil { f.text("base", label: "Base address (hex):", value: String(editor.baseAddress, radix: 16, uppercase: true)) }
        f.check("selection", title: "Selection only", on: !editor.selection.isEmpty && doc.addressedSegments == nil)
        var image = AddressedImage(), size = SRecord.AddressSize.auto, per = 16
        f.run(on: window, validate: {
            guard let n = Int(f.string("perRecord")), (1...250).contains(n) else { return "Bytes per record must be 1–250." }
            per = n; size = [SRecord.AddressSize.auto, .bits16, .bits24, .bits32][f.index("size")]
            do {
                image = try self.imageForExport(base: f.string("base"), selectionOnly: f.bool("selection"))
                _ = try SRecord.export(image, addressSize: size, bytesPerRecord: per)
            } catch { return userMessage(error) }
            return nil
        }, commit: { [weak self] in
            guard let self else { return }
            self.savePanel(name: self.baseName, ext: "s19", message: "Export as Motorola S-record") { url in
                do { try SRecord.export(image, addressSize: size, bytesPerRecord: per).write(to: url, atomically: true, encoding: .ascii); self.statusBar.showMessage("Exported \(url.lastPathComponent).") }
                catch { self.present(error) }
            }
        })
    }

    private func imageForExport(base: String, selectionOnly: Bool) throws -> AddressedImage {
        if doc.addressedSegments != nil { return try doc.currentAddressedImage() }
        guard let b = NumberParser.parseUnsigned(base.isEmpty ? "0" : base, defaultRadix: .hex) else { throw ExportError.invalidOption("Enter a valid base address.") }
        let r = selectionOnly && !editor.selection.isEmpty ? editor.selection.range : 0..<editor.length
        guard r.length <= 256 << 20 else { throw ExportError.invalidOption("Intel HEX / S-record export is limited to 256 MiB.") }
        return AddressedImage(segments: [Segment(address: b &+ UInt64(r.lowerBound), bytes: try editor.model.table.bytes(r))])
    }

    @objc func exportSourceCode(_ sender: Any?) {
        let f = FormSheet(title: "Export Source Code")
        f.popup("lang", label: "Language:", items: CodeLanguage.allCases.map(\.displayName))
        f.text("name", label: "Array name:", value: "data")
        f.text("perLine", label: "Bytes per line:", value: "16")
        f.check("selection", title: "Selection only", on: !editor.selection.isEmpty)
        f.run(on: window, validate: { Int(f.string("perLine")).map { $0 > 0 && $0 <= 256 } == true ? nil : "Bytes per line must be 1–256." }, commit: { [weak self] in
            guard let self else { return }
            let lang = CodeLanguage.allCases[f.index("lang")]
            let opts = CodeExportOptions(bytesPerLine: Int(f.string("perLine")) ?? 16, uppercaseHex: true, arrayName: f.string("name"))
            let range = f.bool("selection") ? self.editor.selection.range : 0..<self.editor.length
            self.streamExport(name: self.baseName, ext: lang.fileExtension) { reader, sink, c in
                try CodeExport.render(reader: reader, range: range, language: lang, options: opts, cancel: c, sink: sink)
            }
        })
    }

    @objc func exportFormatted(_ sender: Any?) {
        let f = FormSheet(title: "Export Formatted Dump")
        f.popup("fmt", label: "Format:", items: DumpFormat.allCases.map(\.displayName))
        f.check("selection", title: "Selection only", on: !editor.selection.isEmpty)
        f.run(on: window, validate: { nil }, commit: { [weak self] in
            guard let self else { return }
            let fmt = DumpFormat.allCases[f.index("fmt")]
            let range = f.bool("selection") ? self.editor.selection.range : 0..<self.editor.length
            let opts = self.dumpOptions()
            self.streamExport(name: self.baseName, ext: fmt.fileExtension) { reader, sink, c in
                try FormattedExport.render(reader: reader, range: range, format: fmt, options: opts, cancel: c, sink: sink)
            }
        })
    }

    /// Streams a text export to a file in the background (no size limit, cancellable).
    private func streamExport(name: String, ext: String, _ render: @escaping (any ByteReader, @escaping (String) throws -> Void, CancellationToken) throws -> Void) {
        savePanel(name: name, ext: ext, message: "Export") { [weak self] url in
            guard let self else { return }
            let snap = self.editor.model.snapshot().table
            JobRunner.run(title: "Exporting \(url.lastPathComponent)", owner: self, work: { cancel, _ in
                let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString.prefix(6))")
                guard let out = OutputStream(url: tmp, append: false) else { throw ExportError.streamWriteFailed("cannot create file") }
                out.open()
                defer { out.close() }
                do {
                    try render(snap, ExportSink.outputStream(out), cancel)
                    out.close()
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
                } catch { try? FileManager.default.removeItem(at: tmp); throw error }
            }) { r in
                if case let .failure(e) = r { self.present(e) } else { self.statusBar.showMessage("Exported \(url.lastPathComponent).") }
            }
        }
    }

    @objc func exportFlattened(_ sender: Any?) {
        guard let image = try? doc.currentAddressedImage(), let lo = image.lowestAddress, let hi = image.endAddress else { return }
        let f = FormSheet(title: "Export Raw Binary")
        f.text("base", label: "Base address (hex):", value: String(lo, radix: 16, uppercase: true))
        f.text("end", label: "End address, exclusive (hex):", value: String(hi, radix: 16, uppercase: true))
        f.text("fill", label: "Gap fill byte (hex):", value: "FF")
        let info = f.note("")
        var plan: FlattenPlan?
        let update = {
            if let b = NumberParser.parseUnsigned(f.string("base")), let e = NumberParser.parseUnsigned(f.string("end")), e > b,
               let fill = NumberParser.parseUnsigned(f.string("fill")), fill <= 0xFF {
                let p = image.flattened(base: b, end: e, fill: UInt8(fill))
                plan = p
                info.stringValue = "Output size: \(p.size) bytes (\(ByteCountFormatter.string(fromByteCount: Int64(p.size), countStyle: .file))): \(p.dataByteCount) data bytes, \(p.fillByteCount) fill bytes\(p.droppedByteCount > 0 ? ", \(p.droppedByteCount) data bytes outside the range are dropped" : "")."
            } else { plan = nil; info.stringValue = "Enter base < end and a fill byte 00–FF." }
        }
        f.run(on: window, onChange: update, validate: { plan == nil ? "Check the addresses and fill byte." : nil }, commit: { [weak self] in
            guard let self, let plan else { return }
            let a = NSAlert()
            a.messageText = "Write \(plan.size) bytes?"
            a.informativeText = "Gaps are filled with \(String(format: "%02X", plan.fill)). Holes are not preserved in a raw binary."
            a.addButton(withTitle: "Continue"); a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
            self.savePanel(name: self.baseName, ext: "bin", message: "Export raw binary") { url in
                JobRunner.run(title: "Writing \(url.lastPathComponent)", owner: self, work: { c, p in
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                    let h = try FileHandle(forWritingTo: url)
                    defer { try? h.close() }
                    try h.truncate(atOffset: 0)
                    try image.writeFlattened(plan, to: h, cancel: c, progress: p)
                }) { r in if case let .failure(e) = r { self.present(e) } }
            }
        })
    }

    // MARK: Search

    @objc func showFind(_ sender: Any?) { showFindSheet(replace: false) }
    @objc func showReplace(_ sender: Any?) { showFindSheet(replace: true) }

    private func showFindSheet(replace: Bool) {
        guard let window else { return }
        FindSheet(replace: replace, hasSelection: !editor.selection.isEmpty).run(on: window) { [weak self] req, action in
            self?.execute(req, action: action)
        }
    }

    @objc func findNext(_ sender: Any?) {
        guard var r = SearchState.shared.last else { showFind(sender); return }
        r.direction = .forward
        execute(r, action: .findNext)
    }

    @objc func findPrevious(_ sender: Any?) {
        guard var r = SearchState.shared.last else { showFind(sender); return }
        r.direction = .backward
        execute(r, action: .findNext)
    }

    private func searchRanges(_ scope: SearchScope) -> [Range<Int64>] {
        let data = editor.layout.dataRanges
        guard scope == .selection, !editor.selection.isEmpty else { return data }
        let s = editor.selection.range
        return data.compactMap { r in let x = max(r.lowerBound, s.lowerBound), y = min(r.upperBound, s.upperBound); return x < y ? x..<y : nil }
    }

    func execute(_ req: SearchRequest, action: FindSheet.Action) {
        lastSearchNeedle = req.needle
        switch action {
        case .findAll: findAll(req)
        case .findNext: findOne(req, wrapAsked: false)
        case .replace: replaceOne(req)
        case .replaceAll: replaceAll(req)
        }
    }

    private func findAll(_ req: SearchRequest) {
        let snap = editor.model.snapshot()
        let ranges = searchRanges(req.scope)
        let doc = self.doc
        JobRunner.run(title: "Searching", owner: self, work: { c, p in
            try ByteSearcher.findAll(req.needle, in: snap.table, ranges: ranges, cancel: c, progress: p)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .failure(e): if case ByteSourceError.cancelled = e { self.statusBar.showMessage("Search cancelled.") } else { self.present(e) }
            case let .success((hits, truncated)):
                self.results.search.rows = hits.map { h in
                    let ctx = self.context(snap.table, h)
                    return ResultRow(columns: [self.editor.formatOffset(h.offset), "\(h.length)", ctx], range: h.offset..<(h.offset + h.length),
                                     revision: snap.revision, document: doc, copyText: "\(self.editor.formatOffset(h.offset))\t\(h.length)\t\(ctx)")
                }
                self.results.search.summary.stringValue = "\(hits.count)\(truncated ? "+ (limit reached)" : "") matches for \(req.needle.description). Double-click or press Return to go to a match."
                self.setResultsVisible(true)
                self.results.show("search")
                self.statusBar.showMessage("\(hits.count) matches found.")
                if let first = hits.first { self.editor.select(range: first.offset..<(first.offset + first.length)); self.hexView.ensureCaretVisible() }
            }
        }
    }

    private func context(_ t: PieceTable, _ h: SearchHit) -> String {
        let a = max(0, h.offset - 4), b = min(t.count, h.offset + h.length + 4)
        guard let bytes = try? t.bytes(a..<min(b, a + 48)) else { return "" }
        let cp = editor.options.codePage
        var hex = ""
        for (i, x) in bytes.enumerated() {
            let o = a + Int64(i)
            if o == h.offset { hex += "[" }
            hex += String(format: "%02X", x)
            if o == h.offset + h.length - 1 { hex += "]" }
            hex += " "
        }
        return hex + "  " + String(bytes.map { cp.decode($0) ?? "." })
    }

    private func findOne(_ req: SearchRequest, wrapAsked: Bool) {
        let snap = editor.model.snapshot()
        let s = editor.selection
        let ranges = searchRanges(req.scope)
        let backward = req.direction == .backward
        let from: Int64
        if wrapAsked { from = backward ? snap.table.count : 0 }
        else if req.scope == .entireDocument && s.isEmpty && !backward && editor.caret == 0 { from = 0 }
        else { from = backward ? (s.isEmpty ? editor.caret - 1 : s.range.lowerBound - 1) : (s.isEmpty ? editor.caret : s.range.lowerBound + 1) }
        JobRunner.run(title: "Searching", owner: self, work: { c, _ -> SearchHit? in
            if backward {
                for r in ranges.reversed() where r.lowerBound <= from {
                    if let h = try ByteSearcher.findPrevious(req.needle, in: snap.table, from: from, range: r, cancel: c) { return h }
                }
            } else {
                for r in ranges where r.upperBound > from {
                    if let h = try ByteSearcher.findNext(req.needle, in: snap.table, from: from, range: r, cancel: c) { return h }
                }
            }
            return nil
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .failure(e): if case ByteSourceError.cancelled = e { self.statusBar.showMessage("Search cancelled.") } else { self.present(e) }
            case let .success(hit):
                if let h = hit {
                    self.editor.select(range: h.offset..<(h.offset + h.length))
                    self.hexView.ensureCaretVisible()
                    self.statusBar.showMessage("Found at \(self.editor.formatOffset(h.offset)).")
                } else if !wrapAsked {
                    let a = NSAlert()
                    a.messageText = "No more matches for \(req.needle.description)."
                    a.informativeText = backward ? "Continue searching from the end?" : "Continue searching from the beginning?"
                    a.addButton(withTitle: "Continue"); a.addButton(withTitle: "Cancel")
                    if a.runModal() == .alertFirstButtonReturn { self.findOne(req, wrapAsked: true) }
                } else {
                    NSSound.beep(); self.statusBar.showMessage("No matches for \(req.needle.description).")
                }
            }
        }
    }

    private func replaceOne(_ req: SearchRequest) {
        guard let replacement = req.replacement else { return }
        let s = editor.selection
        if Int64(req.needle.count) == s.range.length, let current = try? editor.model.table.bytes(s.range), current.withUnsafeBufferPointer({ req.needle.matches($0.baseAddress!) }) {
            editor.perform { try self.editor.model.replaceOne(req.needle, at: s.range.lowerBound, with: replacement, selection: s) }
        }
        var next = req; next.direction = .forward
        findOne(next, wrapAsked: false)
    }

    private func replaceAll(_ req: SearchRequest) {
        guard let replacement = req.replacement else { return }
        let model = editor.model
        let snap = model.snapshot()
        let ranges = searchRanges(req.scope)
        JobRunner.run(title: "Replacing", owner: self, work: { c, p in
            try ByteSearcher.findNonOverlapping(req.needle, in: snap.table, ranges: ranges, cancel: c, progress: p)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .failure(e):
                if case ByteSourceError.cancelled = e { self.statusBar.showMessage("Replace All cancelled. The document was not changed.") } else { self.present(e) }
            case let .success(hits):
                guard !hits.isEmpty else { NSSound.beep(); self.statusBar.showMessage("No matches for \(req.needle.description)."); return }
                self.editor.perform {
                    try model.applyReplacements(hits, needleCount: req.needle.count, replacement: replacement, expectedRevision: snap.revision, selection: self.editor.selection)
                    return self.editor.selection
                }
                if model.revision != snap.revision { self.statusBar.showMessage("Replaced \(hits.count) occurrences (one undo step).") }
            }
        }
    }

    private func activateSearchResult(_ row: ResultRow) {
        guard let range = row.range else { return }
        if row.revision != editor.model.revision {
            // Stale: re-validate the match against the current revision.
            if let needle = lastSearchNeedle, range.upperBound <= editor.length, let b = try? editor.model.table.bytes(range),
               b.count == needle.count, b.withUnsafeBufferPointer({ needle.matches($0.baseAddress!) }) {
                // still there
            } else {
                NSSound.beep()
                statusBar.showMessage("This result is stale: the document changed and the match is no longer at this offset. Run Find All again.")
                return
            }
        }
        editor.select(range: range)
        hexView.ensureCaretVisible()
        focusGrid()
    }

    // MARK: Analysis

    @objc func showChecksums(_ sender: Any?) {
        ChecksumSheet.run(on: window, hasSelection: !editor.selection.isEmpty) { [weak self] algorithms, selectionOnly in
            guard let self else { return }
            let snap = self.editor.model.snapshot()
            let range = selectionOnly ? self.editor.selection.range : 0..<snap.table.count
            JobRunner.run(title: "Computing checksums", owner: self, work: { c, p in
                try ChecksumAlgorithm.compute(algorithms, reader: snap.table, range: range, cancel: c, progress: p)
            }) { r in
                switch r {
                case let .failure(e): if case ByteSourceError.cancelled = e { self.statusBar.showMessage("Checksum calculation cancelled.") } else { self.present(e) }
                case let .success(results):
                    let scope = selectionOnly ? "Selection \(self.editor.formatOffset(range.lowerBound))–\(range.isEmpty ? "" : self.editor.formatOffset(range.upperBound - 1))" : "Entire document"
                    self.results.checksums.rows = results.map { res in
                        ResultRow(columns: [res.algorithm.displayName, res.hex, "\(scope), \(range.length) bytes"], range: range, revision: snap.revision, document: self.doc,
                                  copyText: "\(res.algorithm.displayName)\t\(res.hex)")
                    }
                    self.results.checksums.summary.stringValue = "\(results.count) results for \(scope.lowercased()) (\(range.length) bytes, including unsaved changes). Select rows and press ⌘C to copy."
                    self.setResultsVisible(true)
                    self.results.show("checksums")
                }
            }
        }
    }

    @objc func showStatistics(_ sender: Any?) {
        let snap = editor.model.snapshot()
        let range = editor.selection.isEmpty ? 0..<snap.table.count : editor.selection.range
        let cp = editor.options.codePage
        JobRunner.run(title: "Computing statistics", owner: self, work: { c, p in try ByteHistogram.compute(reader: snap.table, range: range, cancel: c, progress: p) }) { [weak self] r in
            guard let self else { return }
            switch r {
            case let .failure(e): if case ByteSourceError.cancelled = e { self.statusBar.showMessage("Statistics cancelled.") } else { self.present(e) }
            case let .success(h):
                self.results.histogram.histogram = h
                self.results.stats.rows = (0..<256).map { i in
                    let b = UInt8(i)
                    let row = [String(format: "%02X", i), "\(h.counts[i])", String(format: "%.4f%%", h.percentage(b)), cp.decode(b).map { String($0) } ?? "."]
                    return ResultRow(columns: row, range: nil, revision: snap.revision, document: self.doc, copyText: row.joined(separator: "\t"))
                }
                let top = h.top(5).map { String(format: "%02X (%.2f%%)", $0.byte, h.percentage($0.byte)) }.joined(separator: ", ")
                self.results.stats.summary.stringValue = "\(self.editor.selection.isEmpty ? "Document" : "Selection"): \(h.total) bytes, \(h.distinctValues) distinct values, entropy \(String(format: "%.3f", h.entropyBitsPerByte)) bits/byte. Most frequent: \(top)."
                self.setResultsVisible(true)
                self.results.show("statistics")
            }
        }
    }

    @objc func compareDocuments(_ sender: Any?) {
        CompareSheet.run(on: window, current: doc) { [weak self] left, right, mode in
            self?.runCompare(left: left, right: right, mode: mode)
        }
    }

    func runCompare(left: HexDocument, right: HexDocument, mode: CompareMode = .smart) {
        CompareWindowController.run(left: left, right: right, mode: mode)
    }

    /// Shows a finished comparison in this (left) document's window: coloured highlights, the
    /// Compare results tab, and ⌥⌘] / ⌥⌘[ navigation.
    func showCompareResults(_ ranges: [DiffRange], truncated: Bool, left: HexDocument, right: HexDocument, mode: CompareMode) {
        compareDiffs = ranges
        compareOther = right
        layoutDidChange()
        let s = DiffSummary(ranges)
        results.compare.rows = ranges.prefix(200_000).map { d in
            ResultRow(columns: [CompareColors.name(d.kind), left.editor.formatOffset(d.leftOffset), "\(d.leftLength)", right.editor.formatOffset(d.rightOffset), "\(d.rightLength)"],
                      range: d.leftLength > 0 ? d.leftRange : d.leftOffset..<d.leftOffset, revision: left.model.revision, document: left,
                      copyText: "\(CompareColors.name(d.kind))\t\(d.leftOffset)\t\(d.leftLength)\t\(d.rightOffset)\t\(d.rightLength)")
        }
        results.compare.summary.stringValue = ranges.isEmpty
            ? "“\(left.displayName ?? "")” and “\(right.displayName ?? "")” are identical."
            : "\(mode.shortTitle) compare with “\(right.displayName ?? "")”: \(s.ranges)\(truncated ? "+" : "") differences (\(s.changedRanges) changed, \(s.insertedRanges) inserted, \(s.deletedRanges) deleted). Double-click to show it side by side."
        setResultsVisible(true)
        results.show("compare")
    }

    private func activateCompareRow(_ row: ResultRow) {
        guard let r = row.range else { return }
        editor.select(range: r.isEmpty ? r.lowerBound..<r.lowerBound : r)
        hexView.ensureCaretVisible()
        CompareWindowController.current?.reveal(offset: r.lowerBound)
    }

    @objc func nextDifference(_ sender: Any?) {
        guard let d = compareDiffs.nextDiff(after: editor.selection.isEmpty ? editor.caret : editor.selection.range.lowerBound) else { NSSound.beep(); statusBar.showMessage("No further differences."); return }
        editor.select(range: d.leftLength > 0 ? d.leftRange : d.leftOffset..<d.leftOffset)
        hexView.ensureCaretVisible()
        CompareWindowController.current?.reveal(offset: d.leftOffset)
    }

    @objc func previousDifference(_ sender: Any?) {
        guard let d = compareDiffs.previousDiff(before: editor.selection.isEmpty ? editor.caret : editor.selection.range.lowerBound) else { NSSound.beep(); statusBar.showMessage("No earlier differences."); return }
        editor.select(range: d.leftLength > 0 ? d.leftRange : d.leftOffset..<d.leftOffset)
        hexView.ensureCaretVisible()
        CompareWindowController.current?.reveal(offset: d.leftOffset)
    }
}

extension EditorController {
    /// Offset in the current radix without padding (for prefilling dialogs).
    func formatOffsetPlain(_ o: Int64) -> String { String(o, radix: options.radix.rawValue, uppercase: true) }
}

extension HexEditorView {
    func ensureCaretVisibleIfNeeded() {
        guard let editor else { return }
        let row = editor.layout.position(of: editor.caret).row
        if row < topRow || row >= topRow + fullRows { ensureCaretVisible() }
    }
}
