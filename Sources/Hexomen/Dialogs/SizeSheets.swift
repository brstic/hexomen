import AppKit
import HexomenCore

// MARK: - Building blocks for designed sheets

/// A horizontal bar that shows the file as a strip, with highlighted regions (inserted or selected bytes).
final class FileBarView: NSView {
    struct Segment { var from: Double; var to: Double; var color: NSColor }
    var segments: [Segment] = [] { didSet { needsDisplay = true } }
    var leftCaption = "" { didSet { needsDisplay = true } }
    var rightCaption = "" { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 34) }

    override func draw(_ dirtyRect: NSRect) {
        let bar = NSRect(x: 0, y: 2, width: bounds.width, height: 14)
        let shape = NSBezierPath(roundedRect: bar, xRadius: 4, yRadius: 4)
        NSColor.quaternaryLabelColor.setFill(); shape.fill()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        for s in segments {
            let x0 = bar.minX + bar.width * CGFloat(max(0, min(1, s.from)))
            let x1 = bar.minX + bar.width * CGFloat(max(0, min(1, s.to)))
            s.color.setFill()
            NSRect(x: x0, y: bar.minY, width: max(3, x1 - x0), height: bar.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
        (leftCaption as NSString).draw(at: NSPoint(x: 0, y: 20), withAttributes: a)
        let w = (rightCaption as NSString).size(withAttributes: a).width
        (rightCaption as NSString).draw(at: NSPoint(x: bounds.width - w, y: 20), withAttributes: a)
    }
}

/// Rounded "card" background for the summary area.
final class CardView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        NSColor.controlBackgroundColor.setFill(); p.fill()
        NSColor.separatorColor.setStroke(); p.lineWidth = 1; p.stroke()
    }
}

/// A sheet laid out as titled sections with a summary card and live updates; the primary button
/// validates again when pressed.
class DesignedSheet: NSObject {
    let window: NSWindow
    let width: CGFloat
    private let stack = NSStackView()
    let okButton: NSButton
    private var commitAction: (() -> Void)?
    private var refresh: (() -> Bool)?
    private static var live: Set<DesignedSheet> = []
    private(set) var controls: [String: NSControl] = [:]

    init(title: String, subtitle: String, okTitle: String, width: CGFloat = 540) {
        self.width = width
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 300), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: true)
        window.title = title
        okButton = NSButton(title: okTitle, target: nil, action: nil)
        super.init()
        let t = NSTextField(labelWithString: title)
        t.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        let st = NSTextField(labelWithString: subtitle)
        st.font = NSFont.systemFont(ofSize: 12)
        st.textColor = .secondaryLabelColor
        st.lineBreakMode = .byTruncatingMiddle
        let header = NSStackView(views: [t, st]); header.orientation = .vertical; header.alignment = .leading; header.spacing = 2
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(header)
        stack.setCustomSpacing(18, after: header)
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: width),
        ])
        window.contentView = content
        okButton.target = self; okButton.action = #selector(ok)
        okButton.keyEquivalent = "\r"
        okButton.setAccessibilityIdentifier("formOK")
    }

    var innerWidth: CGFloat { width - 48 }

    /// Adds a full-width row.
    func add(_ v: NSView, spacingAfter: CGFloat? = nil) {
        stack.addArrangedSubview(v)
        v.widthAnchor.constraint(equalToConstant: innerWidth).isActive = true
        if let s = spacingAfter { stack.setCustomSpacing(s, after: v) }
    }

    /// A small uppercase section title followed by its content rows.
    func section(_ title: String, _ rows: [NSView]) {
        let l = NSTextField(labelWithString: title.uppercased())
        l.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        l.textColor = .secondaryLabelColor
        let s = NSStackView(views: [l] + rows)
        s.orientation = .vertical; s.alignment = .leading; s.spacing = 7
        for r in rows { r.widthAnchor.constraint(lessThanOrEqualToConstant: innerWidth).isActive = true }
        add(s)
    }

    func segmented(_ id: String, _ labels: [String], selected: Int) -> NSSegmentedControl {
        let c = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: self, action: #selector(changed))
        c.selectedSegment = selected
        c.segmentStyle = .rounded
        c.setAccessibilityIdentifier(id)
        controls[id] = c
        return c
    }

    func field(_ id: String, value: String, placeholder: String, width: CGFloat, large: Bool = false) -> NSTextField {
        let f = NSTextField(string: value)
        f.placeholderString = placeholder
        f.font = large ? NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium) : NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        f.controlSize = large ? .large : .regular
        f.widthAnchor.constraint(equalToConstant: width).isActive = true
        f.setAccessibilityIdentifier(id)
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSControl.textDidChangeNotification, object: f)
        controls[id] = f
        return f
    }

    func pill(_ id: String, _ title: String, _ action: @escaping () -> Void) -> NSButton {
        let b = ClosureButton(title: title, handler: { [weak self] in action(); self?.changed() })
        b.bezelStyle = .push
        b.controlSize = .small
        b.font = NSFont.systemFont(ofSize: 11)
        b.setAccessibilityIdentifier(id)
        controls[id] = b
        return b
    }

    func row(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let r = NSStackView(views: views); r.spacing = spacing; r.alignment = .centerY
        return r
    }

    func wrapRows(_ buttons: [NSButton], perRow: Int) -> NSStackView {
        var rows: [NSView] = []
        var i = 0
        while i < buttons.count { rows.append(row(Array(buttons[i..<min(buttons.count, i + perRow)]), spacing: 6)); i += perRow }
        let s = NSStackView(views: rows); s.orientation = .vertical; s.alignment = .leading; s.spacing = 6
        return s
    }

    func caption(_ text: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = NSFont.systemFont(ofSize: 11)
        l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = innerWidth
        return l
    }

    func addButtons() {
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelSheet))
        cancel.keyEquivalent = "\u{1b}"
        cancel.controlSize = .large; okButton.controlSize = .large
        let r = row([NSView(), cancel, okButton], spacing: 10)
        add(r)
    }

    func string(_ id: String) -> String { (controls[id] as? NSTextField)?.stringValue ?? "" }
    func segment(_ id: String) -> Int { (controls[id] as? NSSegmentedControl)?.selectedSegment ?? 0 }
    func set(_ id: String, _ v: String) { (controls[id] as? NSTextField)?.stringValue = v }
    func select(_ id: String, _ i: Int) { (controls[id] as? NSSegmentedControl)?.selectedSegment = i }

    /// `refresh` updates the summary and returns whether the input is valid (enables the primary button).
    func run(on parent: NSWindow?, refresh: @escaping () -> Bool, commit: @escaping () -> Void) {
        self.refresh = refresh; commitAction = commit
        DesignedSheet.live.insert(self)
        changed()
        if let parent { parent.beginSheet(window) } else { window.center(); window.makeKeyAndOrderFront(nil) }
    }

    /// Re-evaluates the input; the summary card shows problems. The primary button stays enabled and
    /// re-validates when pressed, so values set by assistive technologies are always picked up.
    @objc func changed() { _ = refresh?() }
    @objc private func ok() {
        guard refresh?() ?? true else { NSSound.beep(); return }
        close(); commitAction?()
    }
    @objc private func cancelSheet() { close() }
    private func close() {
        if let p = window.sheetParent { p.endSheet(window) } else { window.orderOut(nil) }
        DesignedSheet.live.remove(self)
    }
}

final class ClosureButton: NSButton {
    private var handler: (() -> Void)?
    convenience init(title: String, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.handler = handler
        target = self; action = #selector(fire)
    }
    @objc private func fire() { handler?() }
}

/// Summary card: a big headline, a detail line and a file bar.
final class SummaryCard {
    let view = CardView()
    let headline = NSTextField(labelWithString: "")
    let detail = NSTextField(wrappingLabelWithString: "")
    let bar = FileBarView()
    init(width: CGFloat) {
        headline.font = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
        headline.setAccessibilityIdentifier("summaryHeadline")
        detail.font = NSFont.systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth = width - 32
        detail.setAccessibilityIdentifier("summaryDetail")
        let s = NSStackView(views: [headline, detail, bar])
        s.orientation = .vertical; s.alignment = .leading; s.spacing = 6
        s.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 10, right: 16)
        s.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: view.leadingAnchor), s.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            s.topAnchor.constraint(equalTo: view.topAnchor), s.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bar.widthAnchor.constraint(equalToConstant: width - 32),
        ])
    }
    func error(_ m: String) {
        headline.stringValue = "—"
        detail.stringValue = m
        detail.textColor = .systemOrange
        bar.segments = []
    }
    func ok(_ h: String, _ d: String) {
        headline.stringValue = h; detail.stringValue = d; detail.textColor = .secondaryLabelColor
    }
}

// MARK: - Insert Bytes

enum InsertBytesSheet {
    static func run(on window: NSWindow?, editor e: EditorController, name: String,
                    parsePattern: @escaping (String, Bool) -> Result<[UInt8], String>,
                    commit: @escaping (_ at: Int64, _ count: Int64, _ pattern: [UInt8]) -> Void) {
        let len = e.length
        let caret = e.selection.isEmpty ? e.caret : e.selection.range.lowerBound
        let sh = DesignedSheet(title: "Insert Bytes", subtitle: "“\(name)” · currently \(SizeParser.describe(len))", okTitle: "Insert")
        let w = sh.innerWidth

        // Amount
        let how = sh.segmented("how", ["Add bytes", "Grow file to total size"], selected: 0)
        let count = sh.field("count", value: "16", placeholder: "e.g. 512 or 512k", width: 170, large: true)
        let unit = sh.segmented("unit", ["B", "KB", "MB", "GB"], selected: 0)
        unit.setAccessibilityLabel("Unit")
        func setAmount(_ n: Int64, mode: Int) {
            let (v, u) = DocumentWindowController.bestUnit(max(1, n))
            sh.select("how", mode); sh.set("count", v); sh.select("unit", u.rawValue); sh.select("where", 2)
        }
        func roundUp(_ n: Int64, _ m: Int64) -> Int64 { n % m == 0 ? n + m : (n / m + 1) * m }
        var pow2: Int64 = 1; while pow2 <= len { pow2 <<= 1 }
        let presets = sh.wrapRows([
            sh.pill("presetAdd64K", "+ 64 KB") { setAmount(64 << 10, mode: 0) },
            sh.pill("presetAdd512K", "+ 512 KB") { setAmount(512 << 10, mode: 0) },
            sh.pill("presetAdd1M", "+ 1 MB") { setAmount(1 << 20, mode: 0) },
            sh.pill("presetDouble", "× 2  Double size") { setAmount(max(1, len), mode: 0) },
            sh.pill("presetPad64K", "Pad to next 64 KB") { setAmount(roundUp(len, 64 << 10), mode: 1) },
            sh.pill("presetPad1M", "Pad to next 1 MB") { setAmount(roundUp(len, 1 << 20), mode: 1) },
            sh.pill("presetPow2", "Pad to power of 2") { setAmount(pow2, mode: 1) },
        ], perRow: 4)
        sh.section("Amount", [how, sh.row([count, unit], spacing: 10), presets])

        // Position
        let whereCtl = sh.segmented("where", ["At caret \(e.formatOffset(caret))", "At start", "At end", "At offset…"], selected: 0)
        let offset = sh.field("offset", value: e.formatOffsetPlain(caret), placeholder: "hex offset, or 256k", width: 170)
        let offsetRow = sh.row([offset, sh.caption("Offset in the current base (\(e.options.radix.title.lowercased())); units like 256k work too.")])
        sh.section("Position", [whereCtl, offsetRow])

        // Fill
        let fill = sh.segmented("fill", ["Hex bytes", "Text"], selected: 0)
        let pattern = sh.field("pattern", value: "00", placeholder: "00, FF, DE AD BE EF", width: 200)
        let quickFill = sh.row([sh.pill("fill00", "00") { sh.select("fill", 0); sh.set("pattern", "00") },
                                sh.pill("fillFF", "FF  (erased flash)") { sh.select("fill", 0); sh.set("pattern", "FF") }], spacing: 6)
        sh.section("Fill with", [sh.row([fill, pattern, quickFill], spacing: 10)])

        // Summary
        let card = SummaryCard(width: w)
        sh.add(card.view, spacingAfter: 18)
        sh.addButtons()
        _ = (count, unit, pattern)

        var plan: (Int64, Int64, [UInt8])?
        sh.run(on: window, refresh: {
            offsetRow.isHidden = sh.segment("where") != 3
            plan = nil
            let amount: Int64
            switch SizeParser.parse(sh.string("count"), defaultUnit: SizeUnit(rawValue: sh.segment("unit")) ?? .bytes, radix: .decimal) {
            case let .success(x): amount = x
            case let .failure(err): card.error(err == .empty ? "Enter an amount, e.g. 512 with KB, or 512k." : err.description); return false
            }
            let grow = sh.segment("how") == 1
            let n: Int64
            if grow {
                guard amount > len else { card.error("The file already has \(SizeParser.describe(len)). Enter a larger total size."); return false }
                n = amount - len
            } else {
                guard amount > 0 else { card.error("The amount must be greater than zero."); return false }
                n = amount
            }
            guard n <= Int64.max - len else { card.error("The resulting file would be too large."); return false }
            let at: Int64
            switch sh.segment("where") {
            case 0: at = caret
            case 1: at = 0
            case 2: at = len
            default:
                guard case let .success(o) = SizeParser.parse(sh.string("offset"), defaultUnit: .bytes, radix: e.options.radix.parserRadix) else { card.error("Enter a valid offset."); return false }
                guard o <= len else { card.error("The offset is past the end of the file (\(SizeParser.describe(len)))."); return false }
                at = o
            }
            let pat: [UInt8]
            switch parsePattern(sh.string("pattern"), sh.segment("fill") == 1) {
            case let .success(p) where !p.isEmpty: pat = p
            case .success: card.error("The fill pattern is empty."); return false
            case let .failure(m): card.error(m); return false
            }
            let total = len + n
            let patText = sh.segment("fill") == 1 ? "“\(sh.string("pattern"))”" : CopyFormats.hexString(bytes: Array(pat.prefix(8))) + (pat.count > 8 ? " …" : "")
            card.ok("\(SizeParser.human(len))  →  \(SizeParser.human(total))",
                    "+\(SizeParser.describe(n)) at \(e.formatOffset(at))\(at == len ? " (end)" : at == 0 ? " (start)" : ""), filled with \(patText). Instant, and ⌘Z undoes it in one step.")
            let t = Double(max(1, total))
            card.bar.segments = [.init(from: Double(at) / t, to: Double(at + n) / t, color: NSColor.controlAccentColor)]
            card.bar.leftCaption = "0"
            card.bar.rightCaption = SizeParser.human(total)
            plan = (at, n, pat)
            return true
        }, commit: {
            if let p = plan { commit(p.0, p.1, p.2) }
        })
    }
}

// MARK: - Select Block

enum SelectBlockSheet {
    enum Purpose { case select, delete }

    static func run(on window: NSWindow?, editor e: EditorController, name: String, purpose: Purpose = .select, commit: @escaping (Range<Int64>) -> Void) {
        let len = e.length
        let s = e.selection
        let caret = e.caret
        let radixes: [NumberParser.Radix] = [.hex, .decimal, .octal]
        let deleting = purpose == .delete
        let sh = DesignedSheet(title: deleting ? "Delete Block" : "Select Block", subtitle: "“\(name)” · \(SizeParser.describe(len))", okTitle: deleting ? "Delete" : "Select")
        let w = sh.innerWidth

        let startUnit = sh.segmented("startUnit", ["B", "KB", "MB", "GB"], selected: 0)
        let start = sh.field("start", value: e.formatOffsetPlain(s.range.lowerBound), placeholder: "0, 25F, 64k", width: 170, large: true)
        sh.section("Start", [sh.row([start, startUnit], spacing: 10)])

        let mode = sh.segmented("mode", ["To end offset (inclusive)", "Length", "To end offset (exclusive)"], selected: 1)
        let valueUnit = sh.segmented("valueUnit", ["B", "KB", "MB", "GB"], selected: 0)
        let initial: String = s.isEmpty ? "" : {
            let (v, u) = DocumentWindowController.bestUnit(s.range.length)
            valueUnit.selectedSegment = u.rawValue
            return u == .bytes ? String(s.range.length, radix: e.options.radix.rawValue, uppercase: true) : v
        }()
        let value = sh.field("endOrLength", value: initial, placeholder: "e.g. 128 KB or 1FFFF", width: 170, large: true)
        func pick(_ a: Int64, _ n: Int64) {
            sh.set("start", e.formatOffsetPlain(a)); sh.select("startUnit", 0); sh.select("mode", 1)
            let (v, u) = DocumentWindowController.bestUnit(n)
            sh.select("valueUnit", u.rawValue)
            sh.set("endOrLength", u == .bytes ? String(n, radix: radixes[sh.segment("radix")].rawValue, uppercase: true) : v)
        }
        let presets = sh.wrapRows([
            sh.pill("presetWhole", "Whole file") { pick(0, len) },
            sh.pill("presetFirst64K", "First 64 KB") { pick(0, min(len, 64 << 10)) },
            sh.pill("presetFirst128K", "First 128 KB") { pick(0, min(len, 128 << 10)) },
            sh.pill("presetFirst512K", "First 512 KB") { pick(0, min(len, 512 << 10)) },
            sh.pill("presetFirst1M", "First 1 MB") { pick(0, min(len, 1 << 20)) },
            sh.pill("presetCaretToEnd", "Caret → end") { pick(caret, len - caret) },
            sh.pill("presetStartToCaret", "Start → caret") { pick(0, caret) },
        ], perRow: 4)
        sh.section(deleting ? "Delete" : "Select", [mode, sh.row([value, valueUnit], spacing: 10), presets])

        let radix = sh.segmented("radix", ["Hex", "Decimal", "Octal"], selected: radixes.firstIndex(of: e.options.radix.parserRadix) ?? 0)
        radix.controlSize = .small
        sh.section("Numbers without a unit are", [sh.row([radix, sh.caption("Sizes with units are always decimal: 128k, 128 KB, 1.5 MB. 0x… is always hex.")], spacing: 10)])

        let card = SummaryCard(width: w)
        sh.add(card.view, spacingAfter: 18)
        sh.addButtons()
        _ = (start, value)

        var result: Range<Int64>?
        sh.run(on: window, refresh: {
            result = nil
            let r = radixes[sh.segment("radix")]
            guard case let .success(a) = SizeParser.parse(sh.string("start"), defaultUnit: SizeUnit(rawValue: sh.segment("startUnit")) ?? .bytes, radix: r) else {
                card.error("Enter a valid start, e.g. 0, 25F or 64 KB."); return false
            }
            let v: Int64
            switch SizeParser.parse(sh.string("endOrLength"), defaultUnit: SizeUnit(rawValue: sh.segment("valueUnit")) ?? .bytes, radix: r) {
            case let .success(x): v = x
            case let .failure(err): card.error(err == .empty ? "Enter a length (e.g. 128 KB) or an end offset." : err.description); return false
            }
            let end: Int64
            switch sh.segment("mode") {
            case 0: guard v >= a else { card.error("The end offset must not be before the start."); return false }; end = v + 1
            case 1: let (x, o) = a.addingReportingOverflow(v); if o { card.error("The length is too large."); return false }; end = x
            default: guard v >= a else { card.error("The end offset must not be before the start."); return false }; end = v
            }
            guard a <= len else { card.error("The start is past the end of the file (\(SizeParser.describe(len)))."); return false }
            guard end <= len else { card.error("The block ends at \(SizeParser.describe(end)), but the file has only \(SizeParser.describe(len))."); return false }
            guard end > a else { card.error("The block is empty."); return false }
            let pct = String(format: "%.1f", Double(end - a) * 100 / Double(max(1, len)))
            if deleting {
                card.ok("\(SizeParser.human(len))  →  \(SizeParser.human(len - (end - a)))",
                        "Deletes \(e.formatOffset(a)) – \(e.formatOffset(end - 1)): \(SizeParser.describe(end - a)) (\(pct)% of the file). Later bytes move up; ⌘Z undoes it in one step.")
            } else {
                card.ok("\(e.formatOffset(a)) – \(e.formatOffset(end - 1))", "\(SizeParser.describe(end - a)) of \(SizeParser.human(len)) (\(pct)%)")
            }
            let t = Double(max(1, len))
            card.bar.segments = [.init(from: Double(a) / t, to: Double(end) / t, color: deleting ? NSColor.systemRed : NSColor.controlAccentColor)]
            card.bar.leftCaption = "0"
            card.bar.rightCaption = SizeParser.human(len)
            result = a..<end
            return true
        }, commit: {
            if let r = result { commit(r) }
        })
    }
}
