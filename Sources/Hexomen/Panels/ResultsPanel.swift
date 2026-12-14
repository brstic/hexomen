import AppKit
import HexomenCore

/// A result row that navigates to a document range.
struct ResultRow {
    var columns: [String]
    var range: Range<Int64>?
    var revision: Int?
    weak var document: HexDocument?
    var copyText: String
}

/// A simple table of result rows with keyboard activation (Return / double-click) and Copy.
final class ResultsTable: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let table = ResultsTableView()
    private let scroll = NSScrollView()
    let summary = NSTextField(labelWithString: "")
    var rows: [ResultRow] = [] { didSet { table.reloadData() } }
    var onActivate: ((ResultRow) -> Void)?
    var onEscape: (() -> Void)? { didSet { table.onEscape = onEscape } }

    init(columns: [(String, CGFloat)], identifier: String) {
        super.init(frame: .zero)
        for (i, c) in columns.enumerated() {
            let col = NSTableColumn(identifier: .init("c\(i)"))
            col.title = c.0; col.width = c.1
            table.addTableColumn(col)
        }
        table.dataSource = self; table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.style = .plain
        table.rowSizeStyle = .small
        table.target = self
        table.doubleAction = #selector(activate)
        table.onReturn = { [weak self] in self?.activate() }
        table.onCopy = { [weak self] in self?.copySelection() }
        table.setAccessibilityIdentifier(identifier)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        summary.font = NSFont.systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [summary, scroll])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let idx = Int(tableColumn!.identifier.rawValue.dropFirst())!
        let id = NSUserInterfaceItemIdentifier("cell\(idx)")
        let f = (tableView.makeView(withIdentifier: id, owner: self) as? NSTextField) ?? {
            let f = NSTextField(labelWithString: ""); f.identifier = id
            f.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        let r = rows[row]
        f.stringValue = idx < r.columns.count ? r.columns[idx] : ""
        let stale = r.revision != nil && r.document != nil && r.revision != r.document!.model.revision
        f.textColor = stale ? .tertiaryLabelColor : .labelColor
        f.toolTip = stale ? "The document changed since this result was produced; activating re-validates it." : nil
        return f
    }

    @objc func activate() {
        let i = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard i >= 0 && i < rows.count else { return }
        onActivate?(rows[i])
    }

    func copySelection() {
        let text = table.selectedRowIndexes.map { rows[$0].copyText }.joined(separator: "\n")
        guard !text.isEmpty else { return }
        ClipboardService.writeText(text)
    }
}

final class ResultsTableView: NSTableView {
    var onReturn: (() -> Void)?
    var onCopy: (() -> Void)?
    var onEscape: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onReturn?(); return }
        if event.keyCode == 53 { onEscape?(); return }
        super.keyDown(with: event)
    }
    @objc func copy(_ sender: Any?) { onCopy?() }
}

/// A histogram view of 256 byte counts.
final class HistogramView: NSView {
    var histogram: ByteHistogram? { didSet { needsDisplay = true; updateAccessibility() } }
    override var isFlipped: Bool { false }
    private func updateAccessibility() {
        guard let h = histogram else { return }
        let top = h.top(3).map { String(format: "%02X: %.2f%%", $0.byte, h.percentage($0.byte)) }.joined(separator: ", ")
        setAccessibilityLabel("Byte distribution histogram. Most frequent: \(top)")
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill(); bounds.fill()
        guard let h = histogram, h.total > 0 else { return }
        let maxC = Double(h.counts.max() ?? 1)
        let w = bounds.width / 256
        NSColor.controlAccentColor.setFill()
        for i in 0..<256 {
            let v = Double(h.counts[i]) / maxC
            NSRect(x: CGFloat(i) * w, y: 14, width: max(1, w - 0.5), height: CGFloat(v) * (bounds.height - 18)).fill()
        }
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.secondaryLabelColor]
        for i in stride(from: 0, through: 255, by: 32) {
            (String(format: "%02X", i) as NSString).draw(at: NSPoint(x: CGFloat(i) * w, y: 1), withAttributes: a)
        }
    }
}

final class ResultsPanel: NSView {
    let tabs = NSTabView()
    let search = ResultsTable(columns: [("Offset", 130), ("Length", 70), ("Context", 420)], identifier: "searchResults")
    let checksums = ResultsTable(columns: [("Algorithm", 220), ("Result", 420), ("Range", 220)], identifier: "checksumResults")
    let compare = ResultsTable(columns: [("Type", 80), ("Left offset", 130), ("Left length", 90), ("Right offset", 130), ("Right length", 90)], identifier: "compareResults")
    let stats = ResultsTable(columns: [("Byte", 60), ("Count", 120), ("Percent", 90), ("Char", 60)], identifier: "statisticsResults")
    let histogram = HistogramView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        tabs.tabViewType = .topTabsBezelBorder
        tabs.controlSize = .small
        tabs.font = NSFont.systemFont(ofSize: 11)
        func add(_ title: String, _ id: String, _ v: NSView) {
            let item = NSTabViewItem(identifier: id); item.label = title; item.view = v; tabs.addTabViewItem(item)
        }
        add("Search", "search", search)
        add("Checksums", "checksums", checksums)
        add("Compare", "compare", compare)
        let statsBox = NSSplitView()
        statsBox.isVertical = true
        statsBox.dividerStyle = .thin
        statsBox.addArrangedSubview(histogram)
        statsBox.addArrangedSubview(stats)
        histogram.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        add("Statistics", "statistics", statsBox)
        tabs.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tabs)
        NSLayoutConstraint.activate([
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), tabs.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            tabs.topAnchor.constraint(equalTo: topAnchor, constant: 2), tabs.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        setAccessibilityIdentifier("resultsPanel")
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ id: String) { tabs.selectTabViewItem(withIdentifier: id) }
}
