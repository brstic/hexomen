import AppKit
import HexomenCore

/// Grid colours modelled on the classic Windows hex editor look: blue offsets and column header,
/// alternating byte-column colours so columns are easy to follow, plain text column, dimmed placeholders.
/// All colours are dynamic, so they adapt when the window uses a dark appearance.
enum GridPalette {
    static func dyn(_ light: (CGFloat, CGFloat, CGFloat), _ dark: (CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: nil) { a in
            let c = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        }
    }
    // Light values reproduce the classic Windows hex editor look: offsets and header in #0000BF,
    // even byte columns and text in black, odd byte columns light brown, white background.
    static let offset = dyn((0.0, 0.0, 0.75), (0.45, 0.72, 1.0))
    static let header = offset
    static let byteEven = dyn((0.0, 0.0, 0.0), (0.94, 0.95, 0.97))
    // Odd byte columns: light brown (as in the classic editor), warm tan in dark mode.
    static let byteOdd = dyn((0.62, 0.48, 0.30), (0.86, 0.72, 0.50))
    static let text = byteEven
    static let placeholder = dyn((0.0, 0.0, 0.0), (0.52, 0.55, 0.60))
    static let background = dyn((1, 1, 1), (0.13, 0.14, 0.16))
    /// Classic selection: system-highlight blue with white text.
    static let classicSelection = NSColor(srgbRed: 0.0, green: 0.47, blue: 0.84, alpha: 1)

    static var isClassic: Bool { (UserDefaults.standard.string(forKey: Preferences.theme) ?? "classic") == "classic" }

    /// Classic uses Courier New like the Windows editor; other themes use the system monospaced font.
    static func font(size: CGFloat, bold: Bool = false) -> NSFont {
        if isClassic, let f = NSFont(name: bold ? "CourierNewPS-BoldMT" : "CourierNewPSMT", size: size) { return f }
        return NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
    }
    static let separator = dyn((0.85, 0.87, 0.92), (0.30, 0.32, 0.36))
}

/// The hex/text grid. It draws only visible rows, keeps its scroll position as an Int64 row plus a
/// sub-row pixel offset (no floating-point row arithmetic at extreme offsets), and routes input to
/// its `EditorController`.
final class HexEditorView: NSView {
    var editor: EditorController! {
        didSet { invalidateMetrics(); needsDisplay = true }
    }
    /// Additional highlighted ranges (compare differences, search hits).
    var highlights: [Range<Int64>] = [] { didSet { highlightIndex = highlights.sorted { $0.lowerBound < $1.lowerBound }; needsDisplay = true } }
    /// Coloured highlights (e.g. compare differences), any number; looked up by binary search.
    struct ColoredRange { var range: Range<Int64>; var color: NSColor }
    var coloredHighlights: [ColoredRange] = [] { didSet { coloredIndex = coloredHighlights.filter { !$0.range.isEmpty }.sorted { $0.range.lowerBound < $1.range.lowerBound }; needsDisplay = true } }
    /// Zero-width markers drawn as a bar before the byte at each offset (e.g. "bytes inserted on the other side here").
    var insertionMarkers: [(offset: Int64, color: NSColor)] = [] { didSet { insertionMarkers.sort { $0.offset < $1.offset }; needsDisplay = true } }
    private var highlightIndex: [Range<Int64>] = []
    private var coloredIndex: [ColoredRange] = []

    /// Highlight colour for a byte, if any (binary search; ranges are sorted and non-overlapping).
    func highlightColor(at o: Int64) -> NSColor? {
        var lo = 0, hi = coloredIndex.count - 1
        while lo <= hi {
            let m = (lo + hi) / 2
            let r = coloredIndex[m].range
            if r.contains(o) { return coloredIndex[m].color }
            if o < r.lowerBound { hi = m - 1 } else { lo = m + 1 }
        }
        lo = 0; hi = highlightIndex.count - 1
        while lo <= hi {
            let m = (lo + hi) / 2
            let r = highlightIndex[m]
            if r.contains(o) { return NSColor.systemYellow.withAlphaComponent(0.35) }
            if o < r.lowerBound { hi = m - 1 } else { lo = m + 1 }
        }
        return nil
    }

    private func insertionMarker(at o: Int64) -> NSColor? {
        var lo = 0, hi = insertionMarkers.count - 1
        while lo <= hi {
            let m = (lo + hi) / 2
            if insertionMarkers[m].offset == o { return insertionMarkers[m].color }
            if o < insertionMarkers[m].offset { hi = m - 1 } else { lo = m + 1 }
        }
        return nil
    }
    var onScroll: ((Int64) -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    private(set) var topRow: Int64 = 0
    private var rowPixelOffset: CGFloat = 0
    private var scrollX: CGFloat = 0
    private let vScroller = NSScroller()
    private let hScroller = NSScroller()
    private var dragAnchor: Int64?
    private var dragPane: Pane = .hex
    private var autoscrollTimer: Timer?
    private var lastDragPoint: NSPoint = .zero
    private var isActive = false

    // Metrics
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private var boldFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
    private(set) var charW: CGFloat = 8
    private(set) var rowH: CGFloat = 17
    private var ascent: CGFloat = 12
    private var headerH: CGFloat { rowH + 6 }
    private let leftMargin: CGFloat = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        commonInit()
    }
    required init?(coder: NSCoder) { super.init(coder: coder); commonInit() }

    private func commonInit() {
        wantsLayer = true
        clipsToBounds = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for s in [vScroller, hScroller] {
            s.scrollerStyle = NSScroller.preferredScrollerStyle
            s.controlSize = .regular
            s.target = self
            s.isEnabled = true
            addSubview(s)
        }
        vScroller.action = #selector(vScrolled(_:))
        hScroller.action = #selector(hScrolled(_:))
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Hex editor")
        setAccessibilityIdentifier("hexGrid")
        NotificationCenter.default.addObserver(self, selector: #selector(scrollerStyleChanged), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }

    @objc private func scrollerStyleChanged() { vScroller.scrollerStyle = NSScroller.preferredScrollerStyle; hScroller.scrollerStyle = vScroller.scrollerStyle; needsLayout = true }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { true }

    // MARK: Metrics & geometry

    func invalidateMetrics() {
        let size = editor?.options.fontSize ?? 13
        font = GridPalette.font(size: size)
        boldFont = GridPalette.isClassic ? font : GridPalette.font(size: size, bold: true)
        charW = ceil(("0" as NSString).size(withAttributes: [.font: font]).width * 100) / 100
        rowH = ceil(font.ascender - font.descender + font.leading + (GridPalette.isClassic ? 2 : 3))
        ascent = font.ascender
        needsLayout = true
        needsDisplay = true
    }

    var debugFontName: String { font.fontName }
    var bpr: Int { editor?.options.bytesPerRow ?? 16 }
    var group: Int { max(1, editor?.options.groupSize ?? 1) }
    var showHex: Bool { editor?.options.displayMode != .textOnly }
    var showText: Bool { editor?.options.displayMode != .hexOnly }

    private var offsetColumnWidth: CGFloat { CGFloat(max(9, editor?.addressDigits ?? 8)) * charW }
    private var hexStartX: CGFloat { leftMargin + offsetColumnWidth + charW * 2 }
    private var hexWidth: CGFloat { showHex ? charW * CGFloat(bpr * 2 + (bpr - 1) / group) : 0 }
    private var textStartX: CGFloat { showHex ? hexStartX + hexWidth + charW * 2 : hexStartX }
    var contentWidth: CGFloat { (showText ? textStartX + CGFloat(bpr) * charW : hexStartX + hexWidth) + leftMargin * 2 }

    func hexX(_ c: Int) -> CGFloat { hexStartX + charW * CGFloat(2 * c + c / group) - scrollX }
    func textX(_ c: Int) -> CGFloat { textStartX + charW * CGFloat(c) - scrollX }

    private var scrollerWidth: CGFloat { NSScroller.scrollerWidth(for: .regular, scrollerStyle: vScroller.scrollerStyle) }
    private var legacyScrollers: Bool { vScroller.scrollerStyle == .legacy }
    private var viewportWidth: CGFloat { bounds.width - (legacyScrollers ? scrollerWidth : 0) }
    private var viewportHeight: CGFloat { bounds.height - (legacyScrollers && needsHScroll ? scrollerWidth : 0) }
    private var needsHScroll: Bool { contentWidth > bounds.width - (legacyScrollers ? scrollerWidth : 0) }

    /// Rows fully visible below the header.
    var fullRows: Int64 { Int64(max(1, floor((viewportHeight - headerH) / rowH))) }
    private var maxTopRow: Int64 { max(0, (editor?.layout.rowCount ?? 1) - fullRows) }

    override func layout() {
        super.layout()
        let w = scrollerWidth
        let needH = needsHScroll
        // Only touch subviews when something actually changed: setting scroller geometry or state
        // on every pass can re-invalidate layout while the window is on screen.
        let vf = NSRect(x: bounds.width - w, y: headerH, width: w, height: max(0, bounds.height - headerH - (needH && legacyScrollers ? w : 0)))
        if vScroller.frame != vf { vScroller.frame = vf }
        let hf = NSRect(x: 0, y: bounds.height - w, width: max(0, bounds.width - (legacyScrollers ? w : 0)), height: w)
        if hScroller.frame != hf { hScroller.frame = hf }
        if hScroller.isHidden == needH { hScroller.isHidden = !needH }
        if !needH { scrollX = 0 }
        scrollX = min(scrollX, max(0, contentWidth - viewportWidth))
        clampScroll()
        updateScrollers()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }

    private func clampScroll() {
        if topRow > maxTopRow { topRow = maxTopRow; rowPixelOffset = 0 }
        if topRow < 0 { topRow = 0; rowPixelOffset = 0 }
        if topRow == maxTopRow { rowPixelOffset = 0 }
    }

    private func updateScrollers() {
        guard let editor else { return }
        let total = Double(editor.layout.rowCount)
        let visible = Double(fullRows)
        func set(_ s: NSScroller, knob: CGFloat, value: Double, enabled: Bool) {
            if abs(s.knobProportion - knob) > 0.0001 { s.knobProportion = knob }
            if abs(s.doubleValue - value) > 1e-9 { s.doubleValue = value }
            if s.isEnabled != enabled { s.isEnabled = enabled }
        }
        set(vScroller, knob: CGFloat(min(1, visible / max(total, 1))), value: maxTopRow == 0 ? 0 : Double(topRow) / Double(maxTopRow), enabled: total > visible)
        let cw = contentWidth, vw = viewportWidth
        set(hScroller, knob: CGFloat(min(1, vw / max(cw, 1))), value: cw > vw ? Double(scrollX / (cw - vw)) : 0, enabled: cw > vw)
    }

    @objc private func vScrolled(_ s: NSScroller) {
        switch s.hitPart {
        case .decrementPage: scroll(toRow: topRow - fullRows)
        case .incrementPage: scroll(toRow: topRow + fullRows)
        case .decrementLine: scroll(toRow: topRow - 1)
        case .incrementLine: scroll(toRow: topRow + 1)
        default:
            let target = Int64((s.doubleValue * Double(maxTopRow)).rounded())
            scroll(toRow: target)
        }
    }

    @objc private func hScrolled(_ s: NSScroller) {
        scrollX = CGFloat(s.doubleValue) * max(0, contentWidth - viewportWidth)
        needsDisplay = true
    }

    func scroll(toRow r: Int64, notify: Bool = true) {
        topRow = min(max(0, r), maxTopRow)
        rowPixelOffset = 0
        updateScrollers()
        needsDisplay = true
        if notify { onScroll?(topRow) }
    }

    override func scrollWheel(with event: NSEvent) {
        var dy = event.scrollingDeltaY, dx = event.scrollingDeltaX
        if !event.hasPreciseScrollingDeltas { dy *= rowH * 3; dx *= charW * 3 }
        if dy != 0 {
            var px = rowPixelOffset - dy
            let rows = Int64(floor(px / rowH))
            px -= CGFloat(rows) * rowH
            let (nt, o) = topRow.addingReportingOverflow(rows)
            topRow = o ? (rows < 0 ? 0 : maxTopRow) : nt
            rowPixelOffset = px
            if topRow < 0 { topRow = 0; rowPixelOffset = 0 }
            if topRow >= maxTopRow { topRow = maxTopRow; rowPixelOffset = 0 }
            onScroll?(topRow)
        }
        if dx != 0 { scrollX = min(max(0, scrollX - dx), max(0, contentWidth - viewportWidth)) }
        updateScrollers()
        needsDisplay = true
    }

    func ensureCaretVisible() {
        guard let editor else { return }
        let pos = editor.layout.position(of: editor.caret)
        if pos.row < topRow || (pos.row == topRow && rowPixelOffset > 0) { topRow = pos.row; rowPixelOffset = 0 }
        else if pos.row >= topRow + fullRows { topRow = pos.row - fullRows + 1; rowPixelOffset = 0 }
        clampScroll()
        // Horizontal
        let col = min(pos.column, bpr - 1)
        let x0 = (editor.pane == .hex && showHex ? hexX(col) : textX(col)) + scrollX
        let x1 = x0 + (editor.pane == .hex ? charW * 2 : charW)
        let vw = viewportWidth
        if x0 - scrollX < hexStartX && x0 > hexStartX { scrollX = max(0, x0 - hexStartX) }
        if x1 - scrollX > vw { scrollX = x1 - vw + charW * 2 }
        if x0 < scrollX { scrollX = max(0, x0 - charW * 2) }
        updateScrollers()
        needsDisplay = true
        onScroll?(topRow)
    }

    // MARK: Drawing

    private lazy var hexPairs: [String] = (0...255).map { String(format: "%02X", $0) }
    private lazy var hexPairsLower: [String] = (0...255).map { String(format: "%02x", $0) }

    override func draw(_ dirtyRect: NSRect) {
        GridPalette.background.setFill()
        dirtyRect.intersection(bounds).fill()
        guard let editor else { return }
        let layout = editor.layout
        let opts = editor.options
        let model = editor.model
        let sel = editor.selection.range
        let caret = editor.caret
        let focused = isActive && window?.isKeyWindow == true
        let classic = GridPalette.isClassic && effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        let activeSel = classic ? GridPalette.classicSelection : (focused ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor)
        let inactiveSel = NSColor.unemphasizedSelectedTextBackgroundColor.withAlphaComponent(0.9)
        let changedColor = NSColor.systemRed
        let textColor = GridPalette.text
        let dim = GridPalette.placeholder
        let pairs = opts.uppercaseHex ? hexPairs : hexPairsLower
        let marks = Dictionary(model.bookmarks.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })

        let visibleRows = Int64(ceil((viewportHeight - headerH) / rowH)) + 1
        let lastRow = min(layout.rowCount, topRow + visibleRows)
        var y = headerH - rowPixelOffset
        var r = topRow
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: 0, y: headerH, width: viewportWidth, height: viewportHeight - headerH).clip()
        while r < lastRow {
            let info = layout.row(r)
            let rowRect = NSRect(x: 0, y: y, width: viewportWidth, height: rowH)
            if rowRect.intersects(dirtyRect) {
                drawRow(info, y: y, editor: editor, sel: sel, caret: caret, focused: focused,
                        activeSel: activeSel, inactiveSel: inactiveSel, changedColor: changedColor,
                        textColor: textColor, dim: dim, pairs: pairs, marks: marks)
            }
            y += rowH
            r += 1
        }
        NSGraphicsContext.restoreGraphicsState()
        drawHeader(editor: editor, dim: dim)
    }

    private func drawHeader(editor: EditorController, dim: NSColor) {
        let h = NSRect(x: 0, y: 0, width: bounds.width, height: headerH)
        GridPalette.background.setFill(); h.fill()
        GridPalette.separator.setFill()
        NSRect(x: 0, y: headerH - 1, width: bounds.width, height: 1).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: GridPalette.header]
        let ty = (headerH - rowH) / 2 + 1
        ((GridPalette.isClassic ? "Offset (\(editor.options.radix.short))" : "Offset(\(editor.options.radix.short))") as NSString).draw(at: NSPoint(x: leftMargin - scrollX, y: ty), withAttributes: attrs)
        let caretCol = editor.layout.position(of: editor.caret).column
        if showHex {
            for c in stride(from: 0, to: bpr, by: group) {
                let label = editor.options.radix == .hex ? String(format: "%02X", c) : (editor.options.radix == .decimal ? String(format: "%02d", c) : String(c, radix: 8))
                var a = attrs
                if c <= caretCol && caretCol < c + group { a[.font] = boldFont }
                (label as NSString).draw(at: NSPoint(x: hexX(c), y: ty), withAttributes: a)
            }
        }
        if showText {
            ("Decoded text" as NSString).draw(at: NSPoint(x: textX(0), y: ty), withAttributes: attrs)
        }
    }

    private func drawRow(_ info: RowInfo, y: CGFloat, editor: EditorController, sel: Range<Int64>, caret: Int64, focused: Bool,
                         activeSel: NSColor, inactiveSel: NSColor, changedColor: NSColor, textColor: NSColor, dim: NSColor,
                         pairs: [String], marks: [Int64: Int]) {
        let textY = y + (rowH - (font.ascender - font.descender)) / 2
        // Offset column
        let pos = editor.layout.position(of: caret)
        let isCaretRow: Bool = {
            guard case .data = info.kind else { return false }
            return editor.layout.row(pos.row) == info
        }()
        let offAttrs: [NSAttributedString.Key: Any] = [.font: isCaretRow ? boldFont : font, .foregroundColor: GridPalette.offset]
        if case let .gap(range) = info.kind {
            let msg = "⋯ gap \(editor.options.radix.format(range.lowerBound, digits: 1))–\(editor.options.radix.format(range.upperBound &- 1, digits: 1)) (\(range.upperBound - range.lowerBound) bytes not present) ⋯"
            NSColor.quaternaryLabelColor.withAlphaComponent(0.15).setFill()
            NSRect(x: 0, y: y + 2, width: viewportWidth, height: rowH - 4).fill()
            (msg as NSString).draw(at: NSPoint(x: hexStartX - scrollX, y: textY), withAttributes: [.font: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), .foregroundColor: dim])
            return
        }
        (editor.options.radix.format(info.address, digits: editor.addressDigits) as NSString)
            .draw(at: NSPoint(x: leftMargin - scrollX, y: textY), withAttributes: offAttrs)

        let first = info.firstColumn, end = info.endColumn
        let count = end - first
        var bytes: [UInt8] = [], changed: [Bool] = []
        var readFailed = false
        if count > 0 {
            let o0 = info.offsetOfColumn0 + Int64(first)
            do { (bytes, changed) = try editor.model.table.readMarked(o0..<(o0 + Int64(count)), baseline: editor.model.baseline) }
            catch { readFailed = true }
        }
        let hexPaneActive = editor.pane == .hex
        // Selection & highlight backgrounds
        for c in first..<max(first, end) {
            let o = info.offsetOfColumn0 + Int64(c)
            if let mk = insertionMarker(at: o) {
                mk.setFill()
                if showHex { NSRect(x: hexX(c) - 3, y: y, width: 2.5, height: rowH).fill() }
                if showText { NSRect(x: textX(c) - 1.5, y: y, width: 2.5, height: rowH).fill() }
            }
            let inSel = sel.contains(o)
            let hiColor = inSel ? nil : highlightColor(at: o)
            let inHi = hiColor != nil
            guard inSel || inHi else { continue }
            let joinNext = c + 1 < end && (sel.contains(o + 1) == inSel) && (c + 1) % group != 0
            if showHex {
                let nextSame = c + 1 < end && (inSel ? sel.contains(o + 1) : highlightColor(at: o + 1) != nil)
                let w = charW * 2 + (nextSame ? charW * (joinNext || (c + 1) % group == 0 ? 1 : 0) : 0)
                let col: NSColor = hiColor ?? (hexPaneActive ? activeSel : inactiveSel)
                col.setFill()
                NSRect(x: hexX(c), y: y, width: w, height: rowH).fill()
            }
            if showText {
                let col: NSColor = hiColor ?? (!hexPaneActive ? activeSel : inactiveSel)
                col.setFill()
                NSRect(x: textX(c), y: y, width: charW, height: rowH).fill()
            }
        }
        // Pending nibble preview highlight
        let pending = editor.pending
        // Hex digits
        if showHex && count > 0 {
            for i in 0..<count {
                let c = first + i
                let o = info.offsetOfColumn0 + Int64(c)
                let selected = sel.contains(o)
                // Alternate colours per byte group so columns are easy to follow.
                let columnColor = (c / group) % 2 == 0 ? GridPalette.byteEven : GridPalette.byteOdd
                var color = readFailed ? NSColor.systemOrange : (changed.isEmpty ? columnColor : (changed[i] ? changedColor : columnColor))
                if selected && hexPaneActive && (focused || GridPalette.isClassic) && !changed.isEmpty && !changed[i] { color = GridPalette.isClassic ? .white : NSColor.selectedTextColor }
                var s = readFailed ? "??" : pairs[Int(bytes[i])]
                if let p = pending, p.offset == o, editor.mode == .overwrite {
                    s = String(format: "%X", p.high) + (readFailed ? "?" : String(s.last!))
                    NSColor.systemOrange.withAlphaComponent(0.35).setFill()
                    NSRect(x: hexX(c), y: y, width: charW, height: rowH).fill()
                }
                (s as NSString).draw(at: NSPoint(x: hexX(c), y: textY), withAttributes: [.font: font, .foregroundColor: color])
                if let m = marks[o] { drawBookmark(m, x: hexX(c), y: y) }
            }
        }
        // Text column
        if showText && count > 0 {
            let cp = editor.options.codePage
            for i in 0..<count {
                let c = first + i
                let o = info.offsetOfColumn0 + Int64(c)
                var color = readFailed ? NSColor.systemOrange : (changed.isEmpty ? textColor : (changed[i] ? changedColor : textColor))
                let ch: Character? = readFailed ? "?" : cp.decode(bytes[i])
                if ch == nil { color = color == changedColor ? changedColor : dim }
                if sel.contains(o) && !hexPaneActive && (focused || GridPalette.isClassic) && color != changedColor { color = GridPalette.isClassic ? .white : NSColor.selectedTextColor }
                let str = String(ch ?? ".")
                let x = textX(c)
                if ch?.isASCII ?? true {
                    (str as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: [.font: font, .foregroundColor: color])
                } else {
                    // Center non-ASCII glyphs (possibly from a fallback font) in their fixed cell.
                    let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                    let w = (str as NSString).size(withAttributes: a).width
                    (str as NSString).draw(at: NSPoint(x: x + (charW - w) / 2, y: textY), withAttributes: a)
                }
            }
        }
        // Caret
        if editor.selection.isEmpty && editor.layout.position(of: caret).row == editor.layout.position(of: info.offsetOfColumn0 + Int64(max(first, 0))).row,
           case .data = info.kind {
            let cpos = editor.layout.position(of: caret)
            if editor.layout.row(cpos.row) == info {
                drawCaret(column: cpos.column, y: y, editor: editor, focused: focused)
            }
        }
        if let p = pending, editor.mode == .insert, editor.layout.row(editor.layout.position(of: p.offset).row) == info {
            let c = editor.layout.position(of: p.offset).column
            let x = showHex ? hexX(c) : textX(c)
            let r = NSRect(x: x - 1, y: y + 1, width: charW + 2, height: rowH - 2)
            NSColor.systemOrange.setFill(); NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2).fill()
            (String(format: "%X", p.high) as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: [.font: boldFont, .foregroundColor: NSColor.white])
        }
    }

    private func drawBookmark(_ n: Int, x: CGFloat, y: CGFloat) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: x, y: y))
        p.line(to: NSPoint(x: x + 5, y: y))
        p.line(to: NSPoint(x: x, y: y + 5))
        p.close()
        NSColor.systemBlue.setFill(); p.fill()
    }

    private func drawCaret(column c: Int, y: CGFloat, editor: EditorController, focused: Bool) {
        let accent = NSColor.controlAccentColor
        let hexActive = editor.pane == .hex
        let insert = editor.mode == .insert
        func caretRect(hex: Bool) -> NSRect {
            if hex {
                let x = c >= bpr ? hexX(bpr - 1) + charW * 2 : hexX(c) + (editor.nibble == 1 ? charW : 0)
                return insert ? NSRect(x: x - 1, y: y + 1, width: 2, height: rowH - 2) : NSRect(x: x, y: y + rowH - 3, width: c >= bpr ? 2 : charW, height: 2)
            } else {
                let x = c >= bpr ? textX(bpr) : textX(c)
                return insert ? NSRect(x: x - 1, y: y + 1, width: 2, height: rowH - 2) : NSRect(x: x, y: y + rowH - 3, width: c >= bpr ? 2 : charW, height: 2)
            }
        }
        if showHex {
            let r = caretRect(hex: true)
            if hexActive { (focused ? accent : NSColor.secondaryLabelColor).setFill(); r.fill() }
            else { NSColor.secondaryLabelColor.setStroke(); NSBezierPath(rect: NSRect(x: hexX(min(c, bpr - 1)) - 0.5, y: y + 0.5, width: charW * 2 + 1, height: rowH - 1)).stroke() }
        }
        if showText {
            let r = caretRect(hex: false)
            if !hexActive { (focused ? accent : NSColor.secondaryLabelColor).setFill(); r.fill() }
            else { NSColor.secondaryLabelColor.setStroke(); NSBezierPath(rect: NSRect(x: textX(min(c, bpr - 1)) - 0.5, y: y + 0.5, width: charW + 1, height: rowH - 1)).stroke() }
        }
    }

    // MARK: Hit testing

    /// Center point of a byte cell (view coordinates), scrolling it into view first.
    func point(forOffset o: Int64, pane: Pane, lowNibble: Bool = false) -> NSPoint? {
        guard let editor else { return nil }
        let pos = editor.layout.position(of: o)
        if pos.row < topRow || pos.row >= topRow + fullRows { scroll(toRow: pos.row - fullRows / 2) }
        let y = headerH + CGFloat(pos.row - topRow) * rowH - rowPixelOffset + rowH / 2
        let x = pane == .hex ? hexX(pos.column) + charW * (lowNibble ? 1.5 : 0.5) : textX(pos.column) + charW / 2
        return NSPoint(x: x, y: y)
    }

    struct Hit { var pane: Pane; var row: Int64; var column: Int; var nibble: Int; var offset: Int64; var byteOffset: Int64? }

    func hit(_ p: NSPoint) -> Hit? {
        guard let editor else { return nil }
        let rowF = (p.y - headerH + rowPixelOffset) / rowH
        var row = topRow + Int64(floor(rowF))
        row = min(max(0, row), max(0, editor.layout.rowCount - 1))
        let x = p.x
        var pane: Pane = editor.pane
        var column = 0, nib = 0
        let textBoundary = showHex ? (hexX(bpr - 1) + charW * 2 + textX(0)) / 2 : -CGFloat.greatestFiniteMagnitude
        if showHex && (!showText || x < textBoundary) {
            pane = .hex
            // Find the cell containing x.
            var best = 0
            for c in 0..<bpr where hexX(c) - charW * 0.5 <= x { best = c }
            column = best
            if x >= hexX(best) + charW { nib = 1 }
            if x > hexX(bpr - 1) + charW * 2 { column = bpr; nib = 0 }
        } else if showText {
            pane = .text
            let c = Int(floor((x - textX(0)) / charW))
            column = min(max(0, c), bpr)
        }
        let info = editor.layout.row(row)
        let byteOffset = info.offset(ofColumn: column)
        let offset = editor.layout.nearestOffset(row: row, column: column)
        return Hit(pane: pane, row: row, column: column, nibble: byteOffset == nil ? 0 : nib, offset: offset, byteOffset: byteOffset)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        guard p.y > headerH, let h = hit(p), let editor else { return }
        if h.pane != editor.pane { editor.pane = h.pane }
        if event.modifierFlags.contains(.shift) {
            editor.moveCaret(to: h.byteOffset.map { $0 >= editor.selection.anchor ? $0 + 1 : $0 } ?? h.offset, extend: true)
            dragAnchor = nil
        } else {
            editor.moveCaret(to: h.offset, extend: false, nibble: h.pane == .hex ? h.nibble : 0)
            dragAnchor = h.byteOffset ?? h.offset
            dragPane = h.pane
        }
        if event.clickCount == 2, let b = h.byteOffset { editor.select(range: b..<(b + 1)) }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        lastDragPoint = convert(event.locationInWindow, from: nil)
        updateDrag()
        if lastDragPoint.y < headerH || lastDragPoint.y > viewportHeight {
            if autoscrollTimer == nil {
                autoscrollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.autoscrollTick() }
            }
        } else { autoscrollTimer?.invalidate(); autoscrollTimer = nil }
    }

    private func autoscrollTick() {
        let step: Int64 = lastDragPoint.y < headerH ? -max(1, Int64((headerH - lastDragPoint.y) / rowH) + 1) : max(1, Int64((lastDragPoint.y - viewportHeight) / rowH) + 1)
        scroll(toRow: topRow + step)
        updateDrag()
    }

    private func updateDrag() {
        guard let anchor = dragAnchor, let editor else { return }
        var p = lastDragPoint
        p.y = min(max(p.y, headerH + 1), viewportHeight - 1)
        guard let h = hit(p) else { return }
        let cur = h.byteOffset ?? h.offset
        let len = editor.length
        guard len > 0 else { return }
        let a = min(anchor, len - 1)
        if cur >= a {
            let endEx = h.byteOffset != nil ? cur + 1 : max(cur, a + 1)
            editor.setSelection(ByteSelection(anchor: a, active: min(endEx, len)))
        } else {
            editor.setSelection(ByteSelection(anchor: min(a + 1, len), active: cur))
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        autoscrollTimer?.invalidate(); autoscrollTimer = nil
        dragAnchor = nil
    }

    // MARK: Focus

    override func becomeFirstResponder() -> Bool {
        isActive = true; needsDisplay = true; onFocusChange?(true); return true
    }
    override func resignFirstResponder() -> Bool {
        isActive = false
        editor?.cancelPending()
        needsDisplay = true
        onFocusChange?(false)
        return true
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged), name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged), name: NSWindow.didResignKeyNotification, object: window)
    }
    @objc private func windowKeyChanged() { needsDisplay = true }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard let editor else { return }
        let shift = event.modifierFlags.contains(.shift)
        let cmd = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control)
        switch event.keyCode {
        case 115: // Home
            cmd ? editor.moveCaret(to: 0, extend: shift) : editor.moveToRowEdge(end: false, extend: shift); caretMoved(); return
        case 119: // End
            cmd ? editor.moveCaret(to: editor.length, extend: shift) : editor.moveToRowEdge(end: true, extend: shift); caretMoved(); return
        case 116: editor.moveRows(-fullRows, extend: shift); scroll(toRow: topRow - fullRows); caretMoved(); return // Page Up
        case 121: editor.moveRows(fullRows, extend: shift); scroll(toRow: topRow + fullRows); caretMoved(); return  // Page Down
        case 114: editor.mode = editor.mode == .insert ? .overwrite : .insert; return // Insert / Help key
        default: break
        }
        interpretKeyEvents([event])
    }

    private func caretMoved() { ensureCaretVisible(); needsDisplay = true }

    override func insertText(_ insertString: Any) {
        guard let editor else { return }
        let s = (insertString as? NSAttributedString)?.string ?? (insertString as? String) ?? ""
        if editor.pane == .hex {
            for ch in s {
                guard let d = ch.hexDigitValue else {
                    NSSound.beep()
                    editor.onMessage?("Only hex digits 0–9 and A–F can be typed in the hex pane. Press Tab to type text.")
                    return
                }
                editor.typeHexDigit(UInt8(d))
            }
        } else {
            editor.typeText(s)
        }
        caretMoved()
    }

    override func doCommand(by selector: Selector) {
        if responds(to: selector) { perform(selector, with: nil) } else { super.doCommand(by: selector) }
    }

    override func moveLeft(_ sender: Any?) { editor.moveBy(-1, extend: false); caretMoved() }
    override func moveRight(_ sender: Any?) { editor.moveBy(1, extend: false); caretMoved() }
    override func moveUp(_ sender: Any?) { editor.moveRows(-1, extend: false); caretMoved() }
    override func moveDown(_ sender: Any?) { editor.moveRows(1, extend: false); caretMoved() }
    override func moveLeftAndModifySelection(_ sender: Any?) { editor.moveBy(-1, extend: true); caretMoved() }
    override func moveRightAndModifySelection(_ sender: Any?) { editor.moveBy(1, extend: true); caretMoved() }
    override func moveUpAndModifySelection(_ sender: Any?) { editor.moveRows(-1, extend: true); caretMoved() }
    override func moveDownAndModifySelection(_ sender: Any?) { editor.moveRows(1, extend: true); caretMoved() }
    override func moveWordLeft(_ sender: Any?) { editor.moveNibble(forward: false); caretMoved() }
    override func moveWordRight(_ sender: Any?) { editor.moveNibble(forward: true); caretMoved() }
    override func moveWordLeftAndModifySelection(_ sender: Any?) { editor.moveBy(-1, extend: true); caretMoved() }
    override func moveWordRightAndModifySelection(_ sender: Any?) { editor.moveBy(1, extend: true); caretMoved() }
    override func moveToBeginningOfLine(_ sender: Any?) { editor.moveToRowEdge(end: false, extend: false); caretMoved() }
    override func moveToEndOfLine(_ sender: Any?) { editor.moveToRowEdge(end: true, extend: false); caretMoved() }
    override func moveToLeftEndOfLine(_ sender: Any?) { moveToBeginningOfLine(sender) }
    override func moveToRightEndOfLine(_ sender: Any?) { moveToEndOfLine(sender) }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { editor.moveToRowEdge(end: false, extend: true); caretMoved() }
    override func moveToEndOfLineAndModifySelection(_ sender: Any?) { editor.moveToRowEdge(end: true, extend: true); caretMoved() }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) { moveToBeginningOfLineAndModifySelection(sender) }
    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) { moveToEndOfLineAndModifySelection(sender) }
    override func moveToBeginningOfDocument(_ sender: Any?) { editor.moveCaret(to: 0, extend: false); caretMoved() }
    override func moveToEndOfDocument(_ sender: Any?) { editor.moveCaret(to: editor.length, extend: false); caretMoved() }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { editor.moveCaret(to: 0, extend: true); caretMoved() }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { editor.moveCaret(to: editor.length, extend: true); caretMoved() }
    override func pageUp(_ sender: Any?) { editor.moveRows(-fullRows, extend: false); scroll(toRow: topRow - fullRows); caretMoved() }
    override func pageDown(_ sender: Any?) { editor.moveRows(fullRows, extend: false); scroll(toRow: topRow + fullRows); caretMoved() }
    override func pageUpAndModifySelection(_ sender: Any?) { editor.moveRows(-fullRows, extend: true); caretMoved() }
    override func pageDownAndModifySelection(_ sender: Any?) { editor.moveRows(fullRows, extend: true); caretMoved() }
    override func scrollPageUp(_ sender: Any?) { pageUp(sender) }
    override func scrollPageDown(_ sender: Any?) { pageDown(sender) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { editor.moveToRowEdge(end: false, extend: false); caretMoved() }
    override func scrollToEndOfDocument(_ sender: Any?) { editor.moveToRowEdge(end: true, extend: false); caretMoved() }
    override func insertTab(_ sender: Any?) { togglePane() }
    override func insertBacktab(_ sender: Any?) { togglePane() }
    override func deleteBackward(_ sender: Any?) { editor.deleteBackward(); caretMoved() }
    override func deleteForward(_ sender: Any?) { editor.deleteForward(); caretMoved() }
    override func cancelOperation(_ sender: Any?) { editor.cancelPending(); needsDisplay = true }
    override func insertNewline(_ sender: Any?) { NSSound.beep() }

    func togglePane() {
        guard showHex && showText else { return }
        editor.pane = editor.pane == .hex ? .text : .hex
        needsDisplay = true
    }

    // MARK: Accessibility

    func accessibilityAnnouncement() -> String {
        guard let editor else { return "" }
        let s = editor.selection
        let paneName = editor.pane == .hex ? "hex pane" : "text pane"
        var parts = ["Offset \(editor.formatOffset(s.caret))", paneName]
        if let b = editor.model.byte(at: s.isEmpty ? s.caret : s.range.lowerBound) {
            parts.insert("byte \(String(format: "%02X", b))", at: 1)
        } else { parts.insert("end of file", at: 1) }
        if !s.isEmpty { parts.append("selection \(s.range.length) bytes from \(editor.formatOffset(s.range.lowerBound)) to \(editor.formatOffset(s.range.upperBound - 1))") }
        if editor.mode == .insert { parts.append("insert mode") }
        return parts.joined(separator: ", ")
    }

    override func accessibilityValue() -> Any? { accessibilityAnnouncement() }

    func selectionChanged() {
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .valueChanged)
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: accessibilityAnnouncement(), .priority: NSAccessibilityPriorityLevel.low.rawValue])
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        if let h = hit(p), let editor, let b = h.byteOffset, !editor.selection.range.contains(b) {
            editor.pane = h.pane
            editor.moveCaret(to: b, extend: false)
        }
        let m = NSMenu()
        m.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Paste Insert", action: #selector(NSText.paste(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Paste Write", action: #selector(DocumentWindowController.pasteWrite(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        m.addItem(.separator())
        let copyAs = NSMenuItem(title: "Copy As", action: nil, keyEquivalent: "")
        copyAs.submenu = MainMenu.copyAsMenu()
        m.addItem(copyAs)
        m.addItem(.separator())
        m.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Select Block…", action: #selector(DocumentWindowController.selectBlock(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Fill Selection…", action: #selector(DocumentWindowController.fillSelection(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Insert Bytes…", action: #selector(DocumentWindowController.insertBytes(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Copy Offset", action: #selector(DocumentWindowController.copyOffset(_:)), keyEquivalent: "")
        return m
    }
}
