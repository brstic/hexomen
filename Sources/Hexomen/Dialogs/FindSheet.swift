import AppKit
import HexomenCore

enum SearchDirection: Int { case forward = 0, backward = 1, all = 2 }
enum SearchScope: Int { case fromCaret = 0, entireDocument = 1, selection = 2 }

/// The last search, shared by Find Next / Find Previous (⌘G / ⇧⌘G).
struct SearchRequest {
    var needle: SearchNeedle
    var replacement: [UInt8]?
    var direction: SearchDirection
    var scope: SearchScope
}

final class SearchState {
    static let shared = SearchState()
    var last: SearchRequest?
    // Remembered UI values
    var tab = 0
    var text = "", hex = "", integer = "", float = ""
    var replaceText = "", replaceHex = "", replaceInteger = "", replaceFloat = ""
    var encodingIndex = 0
    var matchCase = false
    var intWidth = 1, intSigned = true, bigEndian = false, floatDouble = false
    var direction = 0, scope = 1
}

/// Tabbed Find / Replace sheet: Text, Hex, Integer, Floating point.
final class FindSheet: NSObject, NSTabViewDelegate {
    enum Action { case findNext, findAll, replace, replaceAll }
    private let window: NSWindow
    private let tabs = NSTabView()
    private let replaceMode: Bool
    private let state = SearchState.shared
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private var textField = NSTextField(), hexField = NSTextField(), intField = NSTextField(), floatField = NSTextField()
    private var rText = NSTextField(), rHex = NSTextField(), rInt = NSTextField(), rFloat = NSTextField()
    private let encoding = NSPopUpButton(), widthPopup = NSPopUpButton(), floatPopup = NSPopUpButton()
    private let matchCase = NSButton(checkboxWithTitle: "Match case", target: nil, action: nil)
    private let signedCheck = NSButton(checkboxWithTitle: "Signed", target: nil, action: nil)
    private let endian = NSSegmentedControl(labels: ["Little endian", "Big endian"], trackingMode: .selectOne, target: nil, action: nil)
    private let endian2 = NSSegmentedControl(labels: ["Little endian", "Big endian"], trackingMode: .selectOne, target: nil, action: nil)
    private let direction = NSSegmentedControl(labels: ["Forward", "Backward", "All"], trackingMode: .selectOne, target: nil, action: nil)
    private let scope = NSPopUpButton()
    private var completion: ((SearchRequest, Action) -> Void)?
    private static var live: FindSheet?

    init(replace: Bool, hasSelection: Bool) {
        replaceMode = replace
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: true)
        window.title = replace ? "Replace" : "Find"
        super.init()
        for (f, id) in [(textField, "findText"), (hexField, "findHex"), (intField, "findInteger"), (floatField, "findFloat"),
                        (rText, "replaceText"), (rHex, "replaceHex"), (rInt, "replaceInteger"), (rFloat, "replaceFloat")] {
            f.setAccessibilityIdentifier(id)
            f.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        }
        textField.stringValue = state.text; hexField.stringValue = state.hex; intField.stringValue = state.integer; floatField.stringValue = state.float
        rText.stringValue = state.replaceText; rHex.stringValue = state.replaceHex; rInt.stringValue = state.replaceInteger; rFloat.stringValue = state.replaceFloat
        encoding.addItems(withTitles: TextSearchEncoding.all.map(\.displayName))
        encoding.selectItem(at: state.encodingIndex)
        matchCase.state = state.matchCase ? .on : .off
        widthPopup.addItems(withTitles: ["8-bit", "16-bit", "32-bit", "64-bit"])
        widthPopup.selectItem(at: state.intWidth)
        signedCheck.state = state.intSigned ? .on : .off
        endian.selectedSegment = state.bigEndian ? 1 : 0
        endian2.selectedSegment = state.bigEndian ? 1 : 0
        floatPopup.addItems(withTitles: ["Single (Float32)", "Double (Float64)"])
        widthPopup.setAccessibilityIdentifier("findIntWidth"); floatPopup.setAccessibilityIdentifier("findFloatType")
        encoding.setAccessibilityIdentifier("findEncoding"); scope.setAccessibilityIdentifier("findScope")
        signedCheck.setAccessibilityIdentifier("findSigned"); matchCase.setAccessibilityIdentifier("findMatchCase")
        endian.setAccessibilityIdentifier("findIntEndian"); endian2.setAccessibilityIdentifier("findFloatEndian"); direction.setAccessibilityIdentifier("findDirection")
        floatPopup.selectItem(at: state.floatDouble ? 1 : 0)
        direction.selectedSegment = state.direction
        scope.addItems(withTitles: ["From caret", "Entire document", "Selection only"])
        scope.selectItem(at: hasSelection && state.scope == 2 ? 2 : (state.scope == 2 ? 1 : state.scope))
        if !hasSelection { scope.item(at: 2)?.isEnabled = false; scope.autoenablesItems = false }

        func tab(_ title: String, _ rows: [[NSView]]) {
            let g = NSGridView(views: rows)
            g.rowSpacing = 8; g.columnSpacing = 8
            g.column(at: 0).xPlacement = .trailing
            let item = NSTabViewItem(identifier: title)
            item.label = title
            let v = NSView(); g.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(g)
            NSLayoutConstraint.activate([g.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12), g.topAnchor.constraint(equalTo: v.topAnchor, constant: 12),
                                         g.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -12), g.bottomAnchor.constraint(lessThanOrEqualTo: v.bottomAnchor, constant: -12)])
            item.view = v
            tabs.addTabViewItem(item)
        }
        func L(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }
        tab("Text", [[L("Search for:"), textField]] + (replace ? [[L("Replace with:"), rText]] : []) + [[L("Encoding:"), encoding], [NSGridCell.emptyContentView, matchCase]])
        tab("Hex", [[L("Hex bytes:"), hexField]] + (replace ? [[L("Replace with:"), rHex]] : []) + [[NSGridCell.emptyContentView, L("Example: DE AD BE EF")]])
        tab("Integer", [[L("Value:"), intField]] + (replace ? [[L("Replace with:"), rInt]] : []) + [[L("Size:"), widthPopup], [NSGridCell.emptyContentView, signedCheck], [L("Byte order:"), endian]])
        tab("Floating Point", [[L("Value:"), floatField]] + (replace ? [[L("Replace with:"), rFloat]] : []) + [[L("Type:"), floatPopup], [L("Byte order:"), endian2],
                                [NSGridCell.emptyContentView, L("Matches the exact IEEE-754 bits (−0 ≠ +0; NaN matches the same payload).")]])
        tabs.selectTabViewItem(at: state.tab)
        tabs.delegate = self
        tabs.setAccessibilityIdentifier("findTabs")

        errorLabel.textColor = .systemRed
        errorLabel.font = NSFont.systemFont(ofSize: 11)
        errorLabel.isHidden = true
        errorLabel.setAccessibilityIdentifier("findError")

        let opts = NSGridView(views: [[L("Direction:"), direction], [L("Scope:"), scope]])
        opts.rowSpacing = 6; opts.column(at: 0).xPlacement = .trailing
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelSheet)); cancel.keyEquivalent = "\u{1b}"
        var buttons: [NSView] = [NSView(), cancel]
        if replace {
            let ra = NSButton(title: "Replace All", target: self, action: #selector(replaceAll))
            ra.setAccessibilityIdentifier("replaceAllButton")
            buttons.append(ra)
            let r = NSButton(title: "Replace", target: self, action: #selector(replaceOne)); r.keyEquivalent = "\r"
            r.setAccessibilityIdentifier("replaceButton")
            buttons.append(r)
        } else {
            let all = NSButton(title: "Find All", target: self, action: #selector(findAll))
            all.setAccessibilityIdentifier("findAllButton")
            buttons.append(all)
            let f = NSButton(title: "Find", target: self, action: #selector(find)); f.keyEquivalent = "\r"
            f.setAccessibilityIdentifier("findButton")
            buttons.append(f)
        }
        let bar = NSStackView(views: buttons)
        let stack = NSStackView(views: [tabs, opts, errorLabel, bar])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView(); content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 540),
            tabs.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: replace ? 200 : 170),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            errorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
        ])
        window.contentView = content
    }

    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) { focusField() }

    private func focusField() {
        let f = [textField, hexField, intField, floatField][tabs.indexOfTabViewItem(tabs.selectedTabViewItem!)]
        window.makeFirstResponder(f)
    }

    func run(on parent: NSWindow, completion: @escaping (SearchRequest, Action) -> Void) {
        self.completion = completion
        FindSheet.live = self
        parent.beginSheet(window)
        focusField()
    }

    private func saveState() {
        state.tab = tabs.indexOfTabViewItem(tabs.selectedTabViewItem!)
        state.text = textField.stringValue; state.hex = hexField.stringValue; state.integer = intField.stringValue; state.float = floatField.stringValue
        state.replaceText = rText.stringValue; state.replaceHex = rHex.stringValue; state.replaceInteger = rInt.stringValue; state.replaceFloat = rFloat.stringValue
        state.encodingIndex = encoding.indexOfSelectedItem; state.matchCase = matchCase.state == .on
        state.intWidth = widthPopup.indexOfSelectedItem; state.intSigned = signedCheck.state == .on
        state.bigEndian = (state.tab == 3 ? endian2 : endian).selectedSegment == 1
        state.floatDouble = floatPopup.indexOfSelectedItem == 1
        state.direction = direction.selectedSegment; state.scope = scope.indexOfSelectedItem
    }

    private func build(_ s: String, matchCaseFlag: Bool) -> Result<SearchNeedle, SearchBuildError> {
        let widths: [IntegerWidth] = [.w8, .w16, .w32, .w64]
        switch tabs.indexOfTabViewItem(tabs.selectedTabViewItem!) {
        case 0: return NeedleBuilder.text(s, encoding: TextSearchEncoding.all[encoding.indexOfSelectedItem], matchCase: matchCaseFlag)
        case 1: return NeedleBuilder.hex(s)
        case 2: return NeedleBuilder.integer(s, width: widths[widthPopup.indexOfSelectedItem], signed: signedCheck.state == .on, bigEndian: endian.selectedSegment == 1)
        default: return NeedleBuilder.float(s, double: floatPopup.indexOfSelectedItem == 1, bigEndian: endian2.selectedSegment == 1)
        }
    }

    private func request(withReplacement: Bool) -> SearchRequest? {
        saveState()
        let idx = tabs.indexOfTabViewItem(tabs.selectedTabViewItem!)
        let find = [textField, hexField, intField, floatField][idx].stringValue
        let needle: SearchNeedle
        switch build(find, matchCaseFlag: matchCase.state == .on) {
        case let .success(n): needle = n
        case let .failure(e): show(e.description); return nil
        }
        var replacement: [UInt8]?
        if withReplacement {
            let r = [rText, rHex, rInt, rFloat][idx].stringValue
            if idx == 1 && r.trimmingCharacters(in: .whitespaces).isEmpty { replacement = [] }
            else if idx == 0 && r.isEmpty { replacement = [] }
            else {
                switch build(r, matchCaseFlag: true) {
                case let .success(n): replacement = n.bytes
                case let .failure(e): show("Replacement: " + e.description); return nil
                }
            }
        }
        return SearchRequest(needle: needle, replacement: replacement, direction: SearchDirection(rawValue: direction.selectedSegment) ?? .forward,
                             scope: SearchScope(rawValue: scope.indexOfSelectedItem) ?? .entireDocument)
    }

    private func show(_ m: String) { errorLabel.stringValue = m; errorLabel.isHidden = false; NSSound.beep() }

    private func finish(_ a: Action, replacement: Bool) {
        guard var r = request(withReplacement: replacement) else { return }
        if a == .findAll { r.direction = .all }
        SearchState.shared.last = r
        close()
        completion?(r, a)
    }

    @objc private func find() { finish(direction.selectedSegment == 2 ? .findAll : .findNext, replacement: false) }
    @objc private func findAll() { finish(.findAll, replacement: false) }
    @objc private func replaceOne() { finish(.replace, replacement: true) }
    @objc private func replaceAll() { finish(.replaceAll, replacement: true) }
    @objc private func cancelSheet() { saveState(); close() }

    private func close() {
        window.sheetParent?.endSheet(window)
        FindSheet.live = nil
    }
}
