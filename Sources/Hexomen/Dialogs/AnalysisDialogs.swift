import AppKit
import HexomenCore

/// Lets the user pick checksum/hash algorithms (plus a custom CRC) and the scope.
enum ChecksumSheet {
    static let defaultsKey = "checksumSelection"

    static func run(on window: NSWindow?, hasSelection: Bool, completion: @escaping ([ChecksumAlgorithm], Bool) -> Void) {
        let algorithms = ChecksumAlgorithm.standardList
        let saved = Set(UserDefaults.standard.stringArray(forKey: defaultsKey) ?? ["CRC-32/ISO-HDLC", "MD5", "SHA-1", "SHA-256"])
        let f = FormSheet(title: "Checksums & Hashes", okTitle: "Compute", width: 520)
        let list = NSStackView()
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 2
        var boxes: [NSButton] = []
        for a in algorithms {
            let b = NSButton(checkboxWithTitle: a.displayName, target: nil, action: nil)
            b.state = saved.contains(where: { a.displayName.hasPrefix($0) }) ? .on : .off
            b.controlSize = .small
            if case let .crc(p) = a {
                b.toolTip = String(format: "width %d, poly 0x%llX, init 0x%llX, refin %@, refout %@, xorout 0x%llX", p.width, p.poly, p.initial, p.reflectIn ? "true" : "false", p.reflectOut ? "true" : "false", p.xorOut)
            }
            boxes.append(b); list.addArrangedSubview(b)
        }
        let scroll = NSScrollView()
        let docView = FlippedView()
        docView.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([list.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 4), list.topAnchor.constraint(equalTo: docView.topAnchor, constant: 4),
                                     list.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -4), list.trailingAnchor.constraint(equalTo: docView.trailingAnchor)])
        docView.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = docView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        docView.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 330).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 220).isActive = true
        f.custom("Algorithms:", scroll)
        f.check("custom", title: "Custom CRC")
        f.text("width", label: "Width (bits):", value: "32", width: 120)
        f.text("poly", label: "Polynomial (hex):", value: "04C11DB7", width: 120)
        f.text("init", label: "Init (hex):", value: "FFFFFFFF", width: 120)
        f.check("refin", title: "Reflect input", on: true)
        f.check("refout", title: "Reflect output", on: true)
        f.text("xorout", label: "XOR out (hex):", value: "FFFFFFFF", width: 120)
        f.popup("scope", label: "Scope:", items: ["Entire document", "Selection"], selected: hasSelection ? 1 : 0)
        if !hasSelection { (f.fields["scope"] as? NSPopUpButton)?.item(at: 1)?.isEnabled = false; (f.fields["scope"] as? NSPopUpButton)?.autoenablesItems = false }
        f.note("Additive checksums sum bytes into the accumulator width without negation. Results include unsaved changes.")
        var chosen: [ChecksumAlgorithm] = []
        f.run(on: window, validate: {
            chosen = zip(algorithms, boxes).filter { $0.1.state == .on }.map(\.0)
            if f.bool("custom") {
                guard let w = Int(f.string("width")), (1...64).contains(w) else { return "CRC width must be 1–64." }
                let mask: UInt64 = w == 64 ? .max : (1 << UInt64(w)) - 1
                guard let poly = NumberParser.parseUnsigned(f.string("poly")), poly <= mask, poly & 1 == 1 || poly != 0 else { return "Enter a valid polynomial that fits the width." }
                guard let ini = NumberParser.parseUnsigned(f.string("init")), ini <= mask else { return "Init must fit the width." }
                guard let xo = NumberParser.parseUnsigned(f.string("xorout")), xo <= mask else { return "XOR out must fit the width." }
                chosen.append(.crc(CRCParameters(name: "Custom CRC-\(w) (poly \(String(poly, radix: 16, uppercase: true)))", width: w, poly: poly, initial: ini,
                                                 reflectIn: f.bool("refin"), reflectOut: f.bool("refout"), xorOut: xo)))
            }
            return chosen.isEmpty ? "Select at least one algorithm." : nil
        }, commit: {
            UserDefaults.standard.set(zip(algorithms, boxes).filter { $0.1.state == .on }.map(\.0.displayName), forKey: defaultsKey)
            completion(chosen, f.index("scope") == 1)
        })
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Chooses the two documents to compare (open documents or files on disk).
enum CompareSheet {
    static func run(on window: NSWindow?, current: HexDocument, completion: @escaping (HexDocument, HexDocument) -> Void) {
        let docs = NSDocumentController.shared.documents.compactMap { $0 as? HexDocument }
        let names = docs.map { $0.displayName ?? "Untitled" }
        let f = FormSheet(title: "Compare", okTitle: "Compare")
        f.popup("left", label: "Left:", items: names + ["Choose File…"], selected: docs.firstIndex(of: current) ?? 0)
        f.popup("right", label: "Right:", items: names + ["Choose File…"], selected: docs.count > 1 ? (docs.firstIndex(of: current) == 0 ? 1 : 0) : names.count)
        f.note("Positional comparison: byte n of the left document is compared with byte n of the right one. Unsaved edits are included.")
        f.run(on: window, validate: {
            if f.index("left") == f.index("right") && f.index("left") < docs.count { return "Choose two different documents." }
            return nil
        }, commit: {
            func resolve(_ i: Int, _ done: @escaping (HexDocument?) -> Void) {
                if i < docs.count { done(docs[i]); return }
                let p = NSOpenPanel()
                p.message = "Choose a file to compare"
                guard p.runModal() == .OK, let url = p.url else { done(nil); return }
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, err in
                    if let err { NSApp.presentError(err) }
                    done(d as? HexDocument)
                }
            }
            resolve(f.index("left")) { l in
                guard let l else { return }
                resolve(f.index("right")) { r in
                    guard let r else { return }
                    completion(l, r)
                }
            }
        })
    }
}

/// Side-by-side synchronized grids for a positional comparison.
final class CompareWindowController: NSWindowController, NSWindowDelegate {
    static weak var current: CompareWindowController?
    private static var strongRef: CompareWindowController?
    let leftView = HexEditorView(), rightView = HexEditorView()
    private var leftEditor: EditorController!, rightEditor: EditorController!
    private var diffs: [DiffRange] = []
    private let info = NSTextField(labelWithString: "")
    private weak var leftDoc: HexDocument?
    private weak var rightDoc: HexDocument?
    private var syncing = false

    static func show(left: HexDocument, right: HexDocument, diffs: [DiffRange]) {
        let wc = current ?? CompareWindowController()
        wc.configure(left: left, right: right, diffs: diffs)
        strongRef = wc
        current = wc
        wc.showWindow(nil)
    }

    init() {
        let w = DocumentWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 700), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Compare"
        w.appearance = Preferences.windowAppearance
        w.tabbingMode = .disallowed
        w.setFrameAutosaveName("HexomenCompare")
        super.init(window: w)
        w.delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) { CompareWindowController.strongRef = nil }

    private func configure(left: HexDocument, right: HexDocument, diffs: [DiffRange]) {
        leftDoc = left; rightDoc = right
        self.diffs = diffs
        leftEditor = EditorController(model: left.model)
        rightEditor = EditorController(model: right.model)
        for (e, src) in [(leftEditor!, left.editor!), (rightEditor!, right.editor!)] { e.options = src.options; e.segments = src.segments; e.mode = .overwrite }
        leftView.editor = leftEditor; rightView.editor = rightEditor
        leftView.highlights = diffs.prefix(5000).map(\.leftRange)
        rightView.highlights = diffs.prefix(5000).map(\.rightRange)
        leftView.onScroll = { [weak self] r in self?.sync(from: self?.leftView, row: r) }
        rightView.onScroll = { [weak self] r in self?.sync(from: self?.rightView, row: r) }
        leftEditor.onSelectionChange = { [weak self] in self?.mirrorSelection(from: true) }
        rightEditor.onSelectionChange = { [weak self] in self?.mirrorSelection(from: false) }
        leftEditor.onContentChange = { [weak self] _ in self?.markStale() }
        rightEditor.onContentChange = { [weak self] _ in self?.markStale() }

        let lTitle = NSTextField(labelWithString: "Left: \(left.displayName ?? "") (\(left.model.length) bytes)")
        let rTitle = NSTextField(labelWithString: "Right: \(right.displayName ?? "") (\(right.model.length) bytes)")
        for t in [lTitle, rTitle] { t.font = NSFont.boldSystemFont(ofSize: 12); t.lineBreakMode = .byTruncatingMiddle }
        info.stringValue = "Positional comparison — \(diffs.count) differing range\(diffs.count == 1 ? "" : "s"). Differences are highlighted in yellow."
        info.textColor = .secondaryLabelColor
        let prev = NSButton(title: "◀ Previous Difference", target: self, action: #selector(prevDiff))
        let next = NSButton(title: "Next Difference ▶", target: self, action: #selector(nextDiff))
        next.keyEquivalent = "]"; next.keyEquivalentModifierMask = [.command, .option]
        prev.keyEquivalent = "["; prev.keyEquivalentModifierMask = [.command, .option]
        let bar = NSStackView(views: [info, NSView(), prev, next])
        let leftCol = NSStackView(views: [lTitle, leftView]); leftCol.orientation = .vertical; leftCol.alignment = .leading
        let rightCol = NSStackView(views: [rTitle, rightView]); rightCol.orientation = .vertical; rightCol.alignment = .leading
        for (c, v) in [(leftCol, leftView), (rightCol, rightView)] { v.widthAnchor.constraint(equalTo: c.widthAnchor).isActive = true }
        let split = NSSplitView(); split.isVertical = true; split.dividerStyle = .thin
        split.addArrangedSubview(leftCol); split.addArrangedSubview(rightCol)
        let stack = NSStackView(views: [bar, split])
        stack.orientation = .vertical; stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        bar.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16).isActive = true
        split.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16).isActive = true
        window?.contentView = stack
        window?.title = "Compare — \(left.displayName ?? "") ↔ \(right.displayName ?? "")"
        leftView.setAccessibilityIdentifier("compareLeft"); rightView.setAccessibilityIdentifier("compareRight")
    }

    private func markStale() {
        info.stringValue = "The documents changed since this comparison. Run Analysis ▸ Compare again to refresh."
        info.textColor = .systemOrange
    }

    private func sync(from v: HexEditorView?, row: Int64) {
        guard !syncing, let v else { return }
        syncing = true
        (v === leftView ? rightView : leftView).scroll(toRow: row, notify: false)
        syncing = false
    }

    private func mirrorSelection(from left: Bool) {
        guard !syncing else { return }
        syncing = true
        let src = left ? leftEditor! : rightEditor!, dst = left ? rightEditor! : leftEditor!
        dst.setSelection(src.selection.clamped(to: dst.length))
        leftView.needsDisplay = true; rightView.needsDisplay = true
        syncing = false
    }

    func reveal(offset: Int64) {
        guard let d = diffs.first(where: { $0.leftOffset == offset }) ?? diffs.first(where: { $0.leftRange.contains(offset) }) else { return }
        leftEditor.select(range: d.leftLength > 0 ? d.leftRange : d.leftOffset..<d.leftOffset)
        rightEditor.select(range: d.rightLength > 0 ? d.rightRange : d.rightOffset..<d.rightOffset)
        leftView.ensureCaretVisible(); rightView.ensureCaretVisible()
    }

    @objc private func nextDiff() {
        guard let d = diffs.nextDiff(after: leftEditor.selection.isEmpty ? leftEditor.caret : leftEditor.selection.range.lowerBound) else { NSSound.beep(); return }
        reveal(offset: d.leftOffset)
    }
    @objc private func prevDiff() {
        guard let d = diffs.previousDiff(before: leftEditor.selection.isEmpty ? leftEditor.caret : leftEditor.selection.range.lowerBound) else { NSSound.beep(); return }
        reveal(offset: d.leftOffset)
    }
}
