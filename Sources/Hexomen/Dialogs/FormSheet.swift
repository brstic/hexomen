import AppKit
import HexomenCore

/// Builds small modal sheets from labelled rows. Validation runs before the sheet closes, and errors
/// are shown inline so input is never applied half-way.
final class FormSheet: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let grid = NSGridView()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let okButton: NSButton
    private var validate: (() -> String?)?
    private var commit: (() -> Void)?
    private var onChange: (() -> Void)?
    private static var live: Set<FormSheet> = []
    private(set) var fields: [String: NSControl] = [:]

    init(title: String, okTitle: String = "OK", width: CGFloat = 380) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 200), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: true)
        window.title = L(title)
        okButton = NSButton(title: L(okTitle), target: nil, action: nil)
        super.init()
        okButton.target = self; okButton.action = #selector(ok)
        okButton.keyEquivalent = "\r"
        okButton.setAccessibilityIdentifier("formOK")
        let cancel = NSButton(title: L("Cancel"), target: self, action: #selector(cancelSheet))
        cancel.keyEquivalent = "\u{1b}"
        let titleLabel = NSTextField(labelWithString: L(title))
        titleLabel.font = NSFont.boldSystemFont(ofSize: 13)
        errorLabel.textColor = .systemRed
        errorLabel.font = NSFont.systemFont(ofSize: 11)
        errorLabel.isHidden = true
        errorLabel.setAccessibilityIdentifier("formError")
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        let buttons = NSStackView(views: [NSView(), cancel, okButton])
        let stack = NSStackView(views: [titleLabel, grid, errorLabel, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: width),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            errorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
        ])
        window.contentView = content
    }

    private func addRow(_ label: String, _ view: NSView) {
        let l = NSTextField(labelWithString: L(label))
        l.alignment = .right
        grid.addRow(with: [l, view])
        grid.column(at: 0).xPlacement = .trailing
        // Label column only as wide as its longest label; the controls get the rest (no empty gutter).
        let labelWidth = grid.column(at: 0).numberOfCells > 0
            ? (0..<grid.numberOfRows).compactMap { (grid.cell(atColumnIndex: 0, rowIndex: $0).contentView as? NSTextField)?.intrinsicContentSize.width }.max() ?? 80
            : 80
        grid.column(at: 0).width = max(60, labelWidth)
        grid.column(at: 1).xPlacement = .leading
    }

    @discardableResult
    func text(_ key: String, label: String, value: String = "", placeholder: String = "", width: CGFloat = 220) -> NSTextField {
        let f = NSTextField(string: value)
        f.placeholderString = placeholder
        f.widthAnchor.constraint(equalToConstant: width).isActive = true
        f.setAccessibilityIdentifier(key)
        f.setAccessibilityLabel(label)
        f.target = self; f.action = #selector(changed)
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSControl.textDidChangeNotification, object: f)
        addRow(label, f); fields[key] = f
        return f
    }

    @discardableResult
    func popup(_ key: String, label: String, items: [String], selected: Int = 0) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.addItems(withTitles: items.map(L))
        p.selectItem(at: selected)
        p.target = self; p.action = #selector(changed)
        p.setAccessibilityIdentifier(key)
        p.setAccessibilityLabel(label)
        addRow(label, p); fields[key] = p
        return p
    }

    @discardableResult
    func check(_ key: String, title: String, on: Bool = false) -> NSButton {
        let b = NSButton(checkboxWithTitle: L(title), target: self, action: #selector(changed))
        b.state = on ? .on : .off
        b.setAccessibilityIdentifier(key)
        addRow("", b); fields[key] = b
        return b
    }

    @discardableResult
    func note(_ text: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: L(text))
        l.font = NSFont.systemFont(ofSize: 11)
        l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = 260
        addRow("", l)
        return l
    }

    func custom(_ label: String, _ view: NSView) { addRow(label, view) }

    /// A text field with a unit popup next to it (bytes / KB / MB / GB).
    @discardableResult
    func textWithUnit(_ key: String, label: String, value: String = "", unitKey: String, unit: SizeUnit = .bytes,
                      placeholder: String = "", width: CGFloat = 160) -> NSTextField {
        let f = NSTextField(string: value)
        f.placeholderString = placeholder
        f.widthAnchor.constraint(equalToConstant: width).isActive = true
        f.setAccessibilityIdentifier(key); f.setAccessibilityLabel(label)
        f.target = self; f.action = #selector(changed)
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSControl.textDidChangeNotification, object: f)
        let p = NSPopUpButton()
        p.addItems(withTitles: SizeUnit.allCases.map(\.title))
        p.selectItem(at: unit.rawValue)
        p.target = self; p.action = #selector(changed)
        p.setAccessibilityIdentifier(unitKey); p.setAccessibilityLabel(label + " unit")
        let row = NSStackView(views: [f, p]); row.spacing = 6
        addRow(label, row)
        fields[key] = f; fields[unitKey] = p
        return f
    }

    func unit(_ key: String) -> SizeUnit { SizeUnit(rawValue: index(key)) ?? .bytes }
    func set(_ key: String, _ value: String) { (fields[key] as? NSTextField)?.stringValue = value }
    func select(_ key: String, _ i: Int) { (fields[key] as? NSPopUpButton)?.selectItem(at: i) }
    func setEnabled(_ key: String, _ on: Bool) { fields[key]?.isEnabled = on }

    func string(_ key: String) -> String { (fields[key] as? NSTextField)?.stringValue ?? "" }
    func index(_ key: String) -> Int { (fields[key] as? NSPopUpButton)?.indexOfSelectedItem ?? 0 }
    func bool(_ key: String) -> Bool { (fields[key] as? NSButton)?.state == .on }

    /// Shows the sheet. `validate` returns an error message or nil; `commit` runs after the sheet closes.
    func run(on parent: NSWindow?, onChange: (() -> Void)? = nil, validate: @escaping () -> String?, commit: @escaping () -> Void) {
        self.validate = validate; self.commit = commit; self.onChange = onChange
        FormSheet.live.insert(self)
        onChange?()
        if let first = grid.numberOfRows > 0 ? (grid.cell(atColumnIndex: 1, rowIndex: 0).contentView as? NSTextField) : nil {
            window.initialFirstResponder = first
        }
        if let parent { parent.beginSheet(window) } else { window.center(); window.makeKeyAndOrderFront(nil) }
    }

    @objc private func changed() { errorLabel.isHidden = true; onChange?() }

    func showError(_ m: String) { errorLabel.stringValue = m; errorLabel.isHidden = false; NSSound.beep() }

    @objc private func ok() {
        if let e = validate?() { showError(e); return }
        close()
        commit?()
    }

    @objc private func cancelSheet() { close() }

    private func close() {
        if let p = window.sheetParent { p.endSheet(window) } else { window.orderOut(nil) }
        FormSheet.live.remove(self)
    }
}

/// Parses Go To input: absolute, signed delta from the caret, or "end-N"/"-N from EOF" forms.
enum GoToParser {
    enum Origin: Int { case start = 0, current = 1, end = 2 }
    static func target(_ text: String, radix: NumberParser.Radix, origin: Origin, caret: Int64, length: Int64) -> Result<Int64, String> {
        var t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return .failure("Enter an offset.") }
        var sign: Int64 = 0
        var org = origin
        if t.lowercased().hasPrefix("end") { org = .end; t = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
        if t.hasPrefix("+") { sign = 1; t.removeFirst(); if org == .start { org = .current } }
        else if t.hasPrefix("-") { sign = -1; t.removeFirst(); if org == .start { org = .current } }
        if t.isEmpty && org == .end { return .success(length) }
        guard let v = NumberParser.parseOffset(t, defaultRadix: radix) else { return .failure("“\(text)” is not a valid \(radix == .hex ? "hexadecimal" : radix == .decimal ? "decimal" : "octal") number.") }
        let s = sign == 0 ? (org == .end ? -1 : 1) : sign
        let base: Int64 = org == .start ? 0 : (org == .current ? caret : length)
        let (delta, o1) = v.multipliedReportingOverflow(by: s)
        let (r, o2) = base.addingReportingOverflow(delta)
        if o1 || o2 || r < 0 || r > length { return .failure("The offset is outside the document (0 to \(length)).") }
        return .success(r)
    }
}
extension String: @retroactive Error {}

/// A readable message for any error: Swift errors use their `description`, Cocoa errors their localized text.
func userMessage(_ e: Error) -> String {
    if type(of: e) is NSError.Type { return e.localizedDescription }
    return String(describing: e)
}
