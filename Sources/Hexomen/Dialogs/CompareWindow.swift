import AppKit
import HexomenCore

enum CompareMode: Int {
    case smart = 0, positional = 1
    var title: String { self == .smart ? "Smart (finds inserted/deleted bytes)" : "Positional (byte n ↔ byte n)" }
    var shortTitle: String { self == .smart ? "Smart" : "Positional" }
}

/// Colours used for differences in both grids, the map and the table.
enum CompareColors {
    static let changed = NSColor.systemOrange.withAlphaComponent(0.40)
    static let inserted = NSColor.systemGreen.withAlphaComponent(0.38)
    static let deleted = NSColor.systemRed.withAlphaComponent(0.32)
    static let changedSolid = NSColor.systemOrange
    static let insertedSolid = NSColor.systemGreen
    static let deletedSolid = NSColor.systemRed

    static func solid(_ k: DiffKind) -> NSColor { k == .changed ? changedSolid : (k == .inserted ? insertedSolid : deletedSolid) }
    static func name(_ k: DiffKind) -> String { k == .changed ? "Changed" : (k == .inserted ? "Inserted" : "Deleted") }
}

/// Horizontal drag handle between the grids and the difference list.
final class ResizeHandleView: NSView {
    var onDrag: ((CGFloat) -> Void)?
    private var last: NSPoint?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill(); bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill(); NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 18, y: bounds.midY - 1.5, width: 36, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
    }
    override func mouseDown(with event: NSEvent) { last = event.locationInWindow }
    override func mouseDragged(with event: NSEvent) {
        guard let l = last else { return }
        let p = event.locationInWindow
        onDrag?(l.y - p.y)   // window coordinates grow upward; dragging down shrinks the list
        last = p
    }
    override func mouseUp(with event: NSEvent) { last = nil }
}

extension Double {
    func clamped(_ lo: Double, _ hi: Double, default d: Double) -> Double { self <= 0 ? d : Swift.min(hi, Swift.max(lo, self)) }
}

/// A small rounded colour swatch drawn directly (no layer), used in the legend.
final class SwatchView: NSView {
    let color: NSColor
    init(color: NSColor) { self.color = color; super.init(frame: NSRect(x: 0, y: 0, width: 12, height: 12)) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) { color.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill() }
}

/// A thin vertical map of where the differences are in the file; click or drag to jump there.
final class DiffMapView: NSView {
    var diffs: [DiffRange] = [] { didSet { needsDisplay = true } }
    var totalLength: Int64 = 1 { didSet { needsDisplay = true } }
    var visible: Range<Int64>? { didSet { needsDisplay = true } }
    var current: Int? { didSet { needsDisplay = true } }
    var onJump: ((Int64) -> Void)?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Difference map")
        setAccessibilityIdentifier("compareMap")
        toolTip = "Where the differences are. Click to jump."
    }
    required init?(coder: NSCoder) { fatalError() }

    private func y(_ o: Int64) -> CGFloat { bounds.height * CGFloat(Double(o) / Double(max(1, totalLength))) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill(); bounds.fill()
        NSColor.separatorColor.setFill(); NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        if let v = visible {
            NSColor.labelColor.withAlphaComponent(0.10).setFill()
            NSRect(x: 1, y: y(v.lowerBound), width: bounds.width - 1, height: max(3, y(v.upperBound) - y(v.lowerBound))).fill()
        }
        // One mark per pixel row; inserted/deleted win over changed so structural edits stay visible.
        let h = max(1, Int(bounds.height))
        var marks = [UInt8](repeating: 0, count: h)
        for d in diffs {
            let a = Int(y(d.leftOffset)), b = Int(y(d.leftOffset + max(1, d.leftLength)))
            let code: UInt8 = d.kind == .changed ? 1 : (d.kind == .inserted ? 2 : 3)
            for p in max(0, a)...min(h - 1, max(a, b)) where marks[p] < code { marks[p] = code }
        }
        for (p, m) in marks.enumerated() where m > 0 {
            let k: DiffKind = m == 1 ? .changed : (m == 2 ? .inserted : .deleted)
            CompareColors.solid(k).setFill()
            NSRect(x: 3, y: CGFloat(p), width: bounds.width - 5, height: 2).fill()
        }
        if let c = current, c < diffs.count {
            NSColor.labelColor.setFill()
            NSRect(x: 1, y: y(diffs[c].leftOffset) - 1, width: bounds.width - 1, height: 3).fill()
        }
    }

    override func mouseDown(with event: NSEvent) { jump(event) }
    override func mouseDragged(with event: NSEvent) { jump(event) }
    private func jump(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        onJump?(Int64(Double(max(0, min(bounds.height, p.y))) / Double(max(1, bounds.height)) * Double(totalLength)))
    }
}

/// Side-by-side comparison of two documents with a difference list, a map, synchronized scrolling
/// (aligned across insertions/deletions) and previous/next navigation.
final class CompareWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation {
    static weak var current: CompareWindowController?
    private static var strongRef: CompareWindowController?

    let leftView = HexEditorView(), rightView = HexEditorView()
    private var leftEditor: EditorController!, rightEditor: EditorController!
    private(set) var diffs: [DiffRange] = []
    private(set) var mode: CompareMode = .smart
    private(set) var currentIndex: Int?
    private weak var leftDoc: HexDocument?
    private weak var rightDoc: HexDocument?
    private var truncated = false
    private var stale = false
    private var syncing = false

    private let modeControl = NSSegmentedControl(labels: ["Smart", "Positional"], trackingMode: .selectOne, target: nil, action: nil)
    private let summary = NSTextField(labelWithString: "")
    private let counter = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let leftTitle = NSTextField(labelWithString: ""), rightTitle = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let map = DiffMapView(frame: .zero)
    private weak var sides: NSSplitView?
    private weak var listScroll: NSScrollView?
    var listHeight: CGFloat { listScroll?.frame.height ?? 0 }
    private var didInitialSplit = false

    /// Grids get ~72% of the height and both sides an equal width once the window has its real size.
    private func applyInitialSplits() {
        guard !didInitialSplit, let sd = sides else { return }
        window?.layoutIfNeeded()
        guard sd.bounds.width > 300 else { return }
        didInitialSplit = true
        sd.setPosition(((sd.bounds.width - sd.dividerThickness) / 2).rounded(), ofDividerAt: 0)
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        applyInitialSplits()
        DispatchQueue.main.async { [weak self] in self?.applyInitialSplits() }
    }

    // MARK: Running a comparison

    /// Compares two documents (including unsaved edits) and shows the result.
    static func run(left: HexDocument, right: HexDocument, mode: CompareMode) {
        let a = left.model.snapshot(), b = right.model.snapshot()
        let owner = left.windowControllers.first as? DocumentWindowController
        JobRunner.run(title: "Comparing", owner: owner, work: { c, p in
            mode == .smart ? try SmartCompare.compare(a.table, b.table, cancel: c, progress: p)
                           : try PositionalCompare.compare(a.table, b.table, cancel: c, progress: p)
        }) { r in
            switch r {
            case let .failure(e):
                if case ByteSourceError.cancelled = e { owner?.statusBar.showMessage("Compare cancelled.") } else { owner?.present(e) }
            case let .success((ranges, truncated)):
                owner?.showCompareResults(ranges, truncated: truncated, left: left, right: right, mode: mode)
                let wc = current ?? CompareWindowController()
                strongRef = wc
                current = wc
                wc.configure(left: left, right: right, diffs: ranges, truncated: truncated, mode: mode)
                wc.showWindow(nil)
                if !ranges.isEmpty { wc.reveal(index: 0) }
            }
        }
    }

    init() {
        let w = DocumentWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 900), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Compare"
        w.appearance = Preferences.windowAppearance
        w.tabbingMode = .disallowed
        w.minSize = NSSize(width: 900, height: 500)
        if !HeadlessTesting.isOn { w.setFrameAutosaveName("HexomenCompareWindow") }
        super.init(window: w)
        w.delegate = self
        buildUI()
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) { CompareWindowController.strongRef = nil }

    // MARK: Layout

    private func buildUI() {
        guard let w = window else { return }
        modeControl.target = self; modeControl.action = #selector(modeChanged)
        modeControl.setToolTip("Smart re-aligns after inserted or deleted bytes; Positional compares byte n with byte n.", forSegment: 0)
        modeControl.setToolTip("Byte n of the left file against byte n of the right file.", forSegment: 1)
        modeControl.setAccessibilityIdentifier("compareMode")
        summary.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        summary.setAccessibilityIdentifier("compareSummary")
        counter.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        counter.setAccessibilityIdentifier("compareCounter")
        detail.font = NSFont.systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.setAccessibilityIdentifier("compareDetail")

        func button(_ title: String, _ symbol: String, _ action: Selector, _ id: String) -> NSButton {
            let b = NSButton(title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(), target: self, action: action)
            b.imagePosition = .imageLeading
            b.bezelStyle = .rounded
            b.setAccessibilityIdentifier(id)
            return b
        }
        let prev = button("Previous", "chevron.up", #selector(previousDifference(_:)), "comparePrevious")
        let next = button("Next", "chevron.down", #selector(nextDifference(_:)), "compareNext")
        prev.toolTip = "Previous difference (⌥⌘[)"; next.toolTip = "Next difference (⌥⌘])"
        let recompare = button("Recompare", "arrow.clockwise", #selector(recompareClicked), "compareRecompare")
        let copy = button("Copy Report", "doc.on.doc", #selector(copyReport), "compareCopyReport")

        let top = NSStackView(views: [modeControl, summary, NSView(), counter, prev, next, recompare, copy])
        top.spacing = 10
        top.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 4, right: 12)

        func swatch(_ k: DiffKind, _ text: String) -> NSView {
            let dot = SwatchView(color: CompareColors.solid(k))
            dot.widthAnchor.constraint(equalToConstant: 12).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 12).isActive = true
            let l = NSTextField(labelWithString: text)
            l.font = NSFont.systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            let s = NSStackView(views: [dot, l]); s.spacing = 4
            return s
        }
        let legend = NSStackView(views: [swatch(.changed, "Changed"), swatch(.inserted, "Only in right (inserted)"),
                                         swatch(.deleted, "Only in left (deleted)"), detail, NSView()])
        legend.spacing = 16
        legend.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 6, right: 12)

        for t in [leftTitle, rightTitle] {
            t.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            t.lineBreakMode = .byTruncatingMiddle
        }
        leftView.setAccessibilityIdentifier("compareLeft")
        rightView.setAccessibilityIdentifier("compareRight")
        func column(_ title: NSTextField, _ v: HexEditorView) -> NSView {
            let s = NSStackView(views: [title, v])
            s.orientation = .vertical; s.alignment = .leading; s.spacing = 4
            s.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 0, right: 6)
            v.widthAnchor.constraint(equalTo: s.widthAnchor, constant: -12).isActive = true
            return s
        }
        let sides = NSSplitView()
        sides.isVertical = true
        sides.dividerStyle = .paneSplitter
        sides.addArrangedSubview(column(leftTitle, leftView))
        sides.addArrangedSubview(column(rightTitle, rightView))
        map.onJump = { [weak self] o in self?.jump(toLeftOffset: o) }
        let center = NSView()
        for v in [sides, map] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; center.addSubview(v) }
        NSLayoutConstraint.activate([
            sides.leadingAnchor.constraint(equalTo: center.leadingAnchor), sides.topAnchor.constraint(equalTo: center.topAnchor),
            sides.bottomAnchor.constraint(equalTo: center.bottomAnchor), sides.trailingAnchor.constraint(equalTo: map.leadingAnchor),
            map.trailingAnchor.constraint(equalTo: center.trailingAnchor), map.topAnchor.constraint(equalTo: center.topAnchor, constant: 26),
            map.bottomAnchor.constraint(equalTo: center.bottomAnchor), map.widthAnchor.constraint(equalToConstant: 18),
        ])
        self.sides = sides

        // Difference list
        let cols: [(String, String, CGFloat)] = [("n", "#", 50), ("kind", "Type", 80), ("lo", "Left offset", 110), ("ll", "Left length", 90),
                                                 ("ro", "Right offset", 110), ("rl", "Right length", 90), ("lb", "Left bytes", 220), ("rb", "Right bytes", 220)]
        for (id, title, w) in cols {
            let c = NSTableColumn(identifier: .init(id)); c.title = title; c.width = w; c.minWidth = 40
            table.addTableColumn(c)
        }
        table.dataSource = self; table.delegate = self
        table.style = .plain
        table.rowSizeStyle = .small
        table.usesAlternatingRowBackgroundColors = true
        table.gridStyleMask = [.solidVerticalGridLineMask]
        table.target = self; table.action = #selector(tableClicked)
        table.setAccessibilityIdentifier("compareTable")
        table.setAccessibilityLabel("Differences")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        // Grids on top take all remaining height; the list below has a draggable height (default 220 pt).
        let handle = ResizeHandleView()
        let root = NSView()
        for v in [top, legend, center, handle, scroll] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        let tableHeight = scroll.heightAnchor.constraint(equalToConstant: CGFloat(UserDefaults.standard.double(forKey: "compareListHeight").clamped(120, 600, default: 220)))
        tableHeight.priority = NSLayoutConstraint.Priority(999)
        handle.onDrag = { [weak root] dy in
            guard let root else { return }
            let maxH = max(120, root.bounds.height - 300)
            tableHeight.constant = min(maxH, max(100, tableHeight.constant - dy))
            UserDefaults.standard.set(Double(tableHeight.constant), forKey: "compareListHeight")
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor), top.leadingAnchor.constraint(equalTo: root.leadingAnchor), top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            legend.topAnchor.constraint(equalTo: top.bottomAnchor), legend.leadingAnchor.constraint(equalTo: root.leadingAnchor), legend.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            center.topAnchor.constraint(equalTo: legend.bottomAnchor), center.leadingAnchor.constraint(equalTo: root.leadingAnchor), center.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            handle.topAnchor.constraint(equalTo: center.bottomAnchor), handle.leadingAnchor.constraint(equalTo: root.leadingAnchor), handle.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            handle.heightAnchor.constraint(equalToConstant: 8),
            scroll.topAnchor.constraint(equalTo: handle.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            tableHeight, center.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
        w.contentView = root
        self.listScroll = scroll
    }

    // MARK: Configuration

    private func configure(left: HexDocument, right: HexDocument, diffs: [DiffRange], truncated: Bool, mode: CompareMode) {
        leftDoc = left; rightDoc = right
        self.diffs = diffs
        self.truncated = truncated
        self.mode = mode
        stale = false
        currentIndex = nil
        modeControl.selectedSegment = mode.rawValue
        leftEditor = EditorController(model: left.model)
        rightEditor = EditorController(model: right.model)
        for (e, src) in [(leftEditor!, left.editor!), (rightEditor!, right.editor!)] {
            e.options = src.options; e.segments = src.segments; e.mode = .overwrite
        }
        leftView.editor = leftEditor; rightView.editor = rightEditor
        applyHighlights()
        leftView.onScroll = { [weak self] _ in self?.syncScroll(fromLeft: true) }
        rightView.onScroll = { [weak self] _ in self?.syncScroll(fromLeft: false) }
        leftEditor.onSelectionChange = { [weak self] in self?.mirrorSelection(fromLeft: true) }
        rightEditor.onSelectionChange = { [weak self] in self?.mirrorSelection(fromLeft: false) }
        leftEditor.onContentChange = { [weak self] _ in self?.markStale() }
        rightEditor.onContentChange = { [weak self] _ in self?.markStale() }
        leftTitle.stringValue = "Left: \(left.displayName ?? "")  ·  \(left.model.length) bytes"
        rightTitle.stringValue = "Right: \(right.displayName ?? "")  ·  \(right.model.length) bytes"
        map.diffs = diffs
        map.totalLength = max(1, left.model.length)
        window?.title = "Compare — \(left.displayName ?? "") ↔ \(right.displayName ?? "")"
        table.reloadData()
        updateSummary()
        updateCounter()
        syncScroll(fromLeft: true)
    }

    private func applyHighlights() {
        var l: [HexEditorView.ColoredRange] = [], r: [HexEditorView.ColoredRange] = []
        var lm: [(offset: Int64, color: NSColor)] = [], rm: [(offset: Int64, color: NSColor)] = []
        for d in diffs {
            switch d.kind {
            case .changed:
                l.append(.init(range: d.leftRange, color: CompareColors.changed))
                r.append(.init(range: d.rightRange, color: CompareColors.changed))
            case .inserted:
                r.append(.init(range: d.rightRange, color: CompareColors.inserted))
                lm.append((d.leftOffset, CompareColors.insertedSolid))
            case .deleted:
                l.append(.init(range: d.leftRange, color: CompareColors.deleted))
                rm.append((d.rightOffset, CompareColors.deletedSolid))
            }
        }
        leftView.coloredHighlights = l; rightView.coloredHighlights = r
        leftView.insertionMarkers = lm; rightView.insertionMarkers = rm
    }

    private func updateSummary() {
        let s = DiffSummary(diffs)
        if stale {
            summary.stringValue = "The documents changed since this comparison — press Recompare."
            summary.textColor = .systemOrange
            return
        }
        summary.textColor = .labelColor
        if diffs.isEmpty {
            summary.stringValue = (leftDoc?.model.length == rightDoc?.model.length) ? "✓ The files are identical." : "No differences found."
            return
        }
        var parts: [String] = []
        if s.changedRanges > 0 { parts.append("\(s.changedRanges) changed (\(s.changedBytes) B)") }
        if s.insertedRanges > 0 { parts.append("\(s.insertedRanges) inserted (\(s.insertedBytes) B)") }
        if s.deletedRanges > 0 { parts.append("\(s.deletedRanges) deleted (\(s.deletedBytes) B)") }
        summary.stringValue = "\(s.ranges)\(truncated ? "+" : "") difference\(s.ranges == 1 ? "" : "s"): " + parts.joined(separator: " · ")
    }

    private func updateCounter() {
        if diffs.isEmpty { counter.stringValue = "—"; detail.stringValue = ""; return }
        guard let i = currentIndex else { counter.stringValue = "– / \(diffs.count)"; detail.stringValue = "Mode: \(mode.title)"; return }
        counter.stringValue = "\(i + 1) / \(diffs.count)"
        let d = diffs[i]
        let lo = leftEditor.formatOffset(d.leftOffset), ro = rightEditor.formatOffset(d.rightOffset)
        switch d.kind {
        case .changed: detail.stringValue = "\(max(d.leftLength, d.rightLength)) byte(s) differ at left \(lo) / right \(ro)" + (d.leftLength != d.rightLength ? " (left \(d.leftLength) B, right \(d.rightLength) B)" : "")
        case .inserted: detail.stringValue = "\(d.rightLength) byte(s) only in the right file at \(ro) (left position \(lo))"
        case .deleted: detail.stringValue = "\(d.leftLength) byte(s) only in the left file at \(lo) (right position \(ro))"
        }
        map.current = i
    }

    private func markStale() {
        guard !stale else { return }
        stale = true
        updateSummary()
    }

    // MARK: Navigation

    func reveal(index i: Int) {
        guard i >= 0, i < diffs.count else { return }
        currentIndex = i
        let d = diffs[i]
        syncing = true
        leftEditor.select(range: d.leftLength > 0 ? d.leftRange : d.leftOffset..<d.leftOffset)
        rightEditor.select(range: d.rightLength > 0 ? d.rightRange : d.rightOffset..<d.rightOffset)
        let lr = leftEditor.layout.position(of: d.leftOffset).row, rr = rightEditor.layout.position(of: d.rightOffset).row
        leftView.scroll(toRow: max(0, lr - 4), notify: false)
        rightView.scroll(toRow: max(0, rr - 4), notify: false)
        leftView.needsDisplay = true; rightView.needsDisplay = true
        syncing = false
        if table.selectedRow != i { table.selectRowIndexes([i], byExtendingSelection: false) }
        table.scrollRowToVisible(i)
        updateCounter()
        updateVisible()
    }

    /// Reveals the difference that contains or starts at a left-side offset (used by the main window).
    func reveal(offset: Int64) {
        if let i = diffs.firstIndex(where: { $0.leftOffset == offset }) ?? diffs.firstIndex(where: { $0.leftRange.contains(offset) }) { reveal(index: i) }
    }

    private func jump(toLeftOffset o: Int64) {
        // Prefer the nearest difference to the clicked position.
        var best: Int?
        var bestDist = Int64.max
        let lo = diffs.lastIndex(startingBefore: o + 1) ?? 0
        for i in max(0, lo - 1)...min(diffs.count - 1, lo + 1) where !diffs.isEmpty {
            let dist = abs(diffs[i].leftOffset - o)
            if dist < bestDist { best = i; bestDist = dist }
        }
        let visibleSpan = Int64(leftView.fullRows) * Int64(leftEditor.options.bytesPerRow) * 4
        if let b = best, bestDist <= visibleSpan { reveal(index: b); return }
        leftView.scroll(toRow: leftEditor.layout.position(of: o).row)
    }

    private var navigationAnchor: Int64 {
        currentIndex.map { diffs[$0].leftOffset } ?? (leftEditor.selection.isEmpty ? leftEditor.caret : leftEditor.selection.range.lowerBound)
    }

    @objc func nextDifference(_ sender: Any?) {
        guard !diffs.isEmpty else { NSSound.beep(); return }
        if let i = currentIndex { i + 1 < diffs.count ? reveal(index: i + 1) : NSSound.beep(); return }
        if let i = diffs.firstIndex(startingAfter: navigationAnchor - 1) { reveal(index: i) } else { NSSound.beep() }
    }

    @objc func previousDifference(_ sender: Any?) {
        guard !diffs.isEmpty else { NSSound.beep(); return }
        if let i = currentIndex { i > 0 ? reveal(index: i - 1) : NSSound.beep(); return }
        if let i = diffs.lastIndex(startingBefore: navigationAnchor) { reveal(index: i) } else { NSSound.beep() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(nextDifference(_:)): return currentIndex.map { $0 + 1 < diffs.count } ?? !diffs.isEmpty
        case #selector(previousDifference(_:)): return currentIndex.map { $0 > 0 } ?? !diffs.isEmpty
        default: return true
        }
    }

    @objc private func modeChanged() {
        let m = CompareMode(rawValue: modeControl.selectedSegment) ?? .smart
        guard m != mode || stale else { return }
        recompare(mode: m)
    }

    @objc private func recompareClicked() { recompare(mode: CompareMode(rawValue: modeControl.selectedSegment) ?? mode) }

    private func recompare(mode m: CompareMode) {
        guard let l = leftDoc, let r = rightDoc else { return }
        CompareWindowController.run(left: l, right: r, mode: m)
    }

    @objc private func copyReport() {
        guard let l = leftDoc, let r = rightDoc else { return }
        var t = "Hexomen compare (\(mode.title))\nLeft:  \(l.fileURL?.path ?? l.displayName ?? "") (\(l.model.length) bytes)\nRight: \(r.fileURL?.path ?? r.displayName ?? "") (\(r.model.length) bytes)\n"
        t += summary.stringValue + "\n\n#\tType\tLeft offset\tLeft length\tRight offset\tRight length\n"
        for (i, d) in diffs.prefix(100_000).enumerated() {
            t += "\(i + 1)\t\(CompareColors.name(d.kind))\t\(leftEditor.formatOffset(d.leftOffset))\t\(d.leftLength)\t\(rightEditor.formatOffset(d.rightOffset))\t\(d.rightLength)\n"
        }
        if diffs.count > 100_000 { t += "… \(diffs.count - 100_000) more\n" }
        ClipboardService.writeText(t)
        detail.stringValue = "Report copied to the clipboard."
    }

    // MARK: Synchronization

    private func firstOffset(of v: HexEditorView, _ e: EditorController) -> Int64 {
        let info = e.layout.row(v.topRow)
        return info.offsetOfColumn0 + Int64(info.firstColumn)
    }

    private func syncScroll(fromLeft: Bool) {
        updateVisible()
        guard !syncing, leftEditor != nil else { return }
        syncing = true
        if fromLeft {
            let o = diffs.mapLeftToRight(firstOffset(of: leftView, leftEditor))
            rightView.scroll(toRow: rightEditor.layout.position(of: o).row, notify: false)
        } else {
            let o = diffs.mapRightToLeft(firstOffset(of: rightView, rightEditor))
            leftView.scroll(toRow: leftEditor.layout.position(of: o).row, notify: false)
        }
        syncing = false
        updateVisible()
    }

    private func updateVisible() {
        guard leftEditor != nil else { return }
        let a = firstOffset(of: leftView, leftEditor)
        map.visible = a..<(a + Int64(leftView.fullRows) * Int64(leftEditor.options.bytesPerRow))
    }

    private func mirrorSelection(fromLeft: Bool) {
        guard !syncing else { return }
        syncing = true
        let (src, dst) = fromLeft ? (leftEditor!, rightEditor!) : (rightEditor!, leftEditor!)
        let map: (Int64) -> Int64 = fromLeft ? { self.diffs.mapLeftToRight($0) } : { self.diffs.mapRightToLeft($0) }
        let s = src.selection
        dst.setSelection(ByteSelection(anchor: map(s.anchor), active: map(s.active)).clamped(to: dst.length))
        leftView.needsDisplay = true; rightView.needsDisplay = true
        // Track the difference under the caret.
        let caretLeft = fromLeft ? s.caret : map(s.caret)
        if let i = diffs.firstIndex(where: { $0.leftRange.contains(caretLeft) || ($0.leftLength == 0 && $0.leftOffset == caretLeft) }) {
            currentIndex = i
            if table.selectedRow != i { table.selectRowIndexes([i], byExtendingSelection: false) }
            updateCounter()
        }
        syncing = false
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { diffs.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue, row < diffs.count else { return nil }
        let d = diffs[row]
        let cellID = NSUserInterfaceItemIdentifier("cmp-" + id)
        let f = (tableView.makeView(withIdentifier: cellID, owner: self) as? NSTextField) ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = cellID
            f.lineBreakMode = .byTruncatingTail
            f.font = id == "kind" ? NSFont.systemFont(ofSize: 11, weight: .semibold) : NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            return f
        }()
        f.textColor = .labelColor
        switch id {
        case "n": f.stringValue = "\(row + 1)"
        case "kind": f.stringValue = CompareColors.name(d.kind); f.textColor = CompareColors.solid(d.kind)
        case "lo": f.stringValue = leftEditor.formatOffset(d.leftOffset)
        case "ll": f.stringValue = "\(d.leftLength)"
        case "ro": f.stringValue = rightEditor.formatOffset(d.rightOffset)
        case "rl": f.stringValue = "\(d.rightLength)"
        case "lb": f.stringValue = preview(leftEditor, d.leftRange)
        case "rb": f.stringValue = preview(rightEditor, d.rightRange)
        default: break
        }
        return f
    }

    private func preview(_ e: EditorController, _ r: Range<Int64>) -> String {
        guard !r.isEmpty else { return "—" }
        let n = min(r.length, 12)
        guard r.lowerBound + n <= e.length, let b = try? e.model.table.bytes(r.lowerBound..<(r.lowerBound + n)) else { return "" }
        return CopyFormats.hexString(bytes: b) + (r.length > n ? " …" : "")
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let i = table.selectedRow
        if i >= 0, i != currentIndex { reveal(index: i) }
    }

    @objc private func tableClicked() {
        let i = table.clickedRow
        if i >= 0 { reveal(index: i) }
    }
}
