import AppKit
import HexomenCore

/// Right-hand Data Inspector: Type / Value table for the bytes at the caret (or the lowest selected
/// offset). Editable converters write through the document's transaction API (one undo unit each).
final class InspectorPanel: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    weak var editor: EditorController?
    var onMessage: ((String) -> Void)?
    var onReturnFocus: (() -> Void)?

    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let littleRadio = NSButton(radioButtonWithTitle: "Little endian", target: nil, action: nil)
    private let bigRadio = NSButton(radioButtonWithTitle: "Big endian", target: nil, action: nil)
    private let hexCheck = NSButton(checkboxWithTitle: "Hexadecimal basis (for integral numbers)", target: nil, action: nil)
    private let x86Popup = NSPopUpButton()
    private let decoder: InstructionDecoder = BasicX86Decoder()
    private var converters: [any DataConverter] = []
    private var rows: [(name: String, value: String, editable: Bool, converter: (any DataConverter)?, width: Int, invalid: Bool)] = []
    private var bytes: [UInt8] = []
    private var baseOffset: Int64 = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityIdentifier("inspector")
        let typeCol = NSTableColumn(identifier: .init("type")); typeCol.title = "Type"; typeCol.width = 110
        let valCol = NSTableColumn(identifier: .init("value")); valCol.title = "Value"; valCol.width = 150
        table.addTableColumn(typeCol); table.addTableColumn(valCol)
        table.dataSource = self; table.delegate = self
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = [.solidHorizontalGridLineMask, .solidVerticalGridLineMask]
        table.intercellSpacing = NSSize(width: 6, height: 2)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        typeCol.minWidth = 70; typeCol.maxWidth = 400; typeCol.resizingMask = .userResizingMask
        valCol.minWidth = 80; valCol.resizingMask = [.userResizingMask, .autoresizingMask]
        table.style = .plain
        table.rowSizeStyle = .small
        table.allowsColumnReordering = false
        table.setAccessibilityLabel("Data inspector")
        table.setAccessibilityIdentifier("inspectorTable")
        table.autosaveName = "InspectorColumns"
        table.autosaveTableColumns = true
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let big = UserDefaults.standard.bool(forKey: Preferences.inspectorBigEndian)
        littleRadio.state = big ? .off : .on; bigRadio.state = big ? .on : .off
        for r in [littleRadio, bigRadio] { r.target = self; r.action = #selector(endianChanged(_:)); r.controlSize = .small }
        littleRadio.setAccessibilityIdentifier("inspectorLittleEndian"); bigRadio.setAccessibilityIdentifier("inspectorBigEndian")
        hexCheck.state = UserDefaults.standard.bool(forKey: Preferences.inspectorHex) ? .on : .off
        hexCheck.target = self; hexCheck.action = #selector(optionsChanged)
        hexCheck.controlSize = .small
        x86Popup.addItems(withTitles: ["x86-16", "x86-32", "x86-64"])
        x86Popup.selectItem(at: 2)
        x86Popup.controlSize = .small
        x86Popup.target = self; x86Popup.action = #selector(optionsChanged)
        x86Popup.setAccessibilityLabel("Instruction set for disassembly row")

        let title = NSTextField(labelWithString: "Data Inspector")
        title.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        title.textColor = .secondaryLabelColor
        let byteOrderLabel = NSTextField(labelWithString: "Byte order")
        byteOrderLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        byteOrderLabel.textColor = .secondaryLabelColor
        let opts = NSStackView(views: [littleRadio, bigRadio, NSView()])
        opts.spacing = 16
        let opts2 = NSStackView(views: [hexCheck])
        let opts3 = NSStackView(views: [NSTextField(labelWithString: "Disassembly:"), x86Popup, NSView()])
        let stack = NSStackView(views: [title, scroll, byteOrderLabel, opts, opts2, opts3])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16),
            opts.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16),
            opts3.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16),
        ])
        converters = ConverterRegistry.all
    }
    required init?(coder: NSCoder) { fatalError() }

    var options: InspectorOptions {
        InspectorOptions(byteOrder: bigRadio.state == .on ? .big : .little,
                         integersAsHex: hexCheck.state == .on,
                         codePage: editor?.options.codePage ?? .windows1252)
    }

    @objc private func endianChanged(_ sender: NSButton) {
        littleRadio.state = sender === littleRadio ? .on : .off
        bigRadio.state = sender === bigRadio ? .on : .off
        optionsChanged()
    }

    @objc private func optionsChanged() {
        UserDefaults.standard.set(bigRadio.state == .on, forKey: Preferences.inspectorBigEndian)
        UserDefaults.standard.set(hexCheck.state == .on, forKey: Preferences.inspectorHex)
        refresh()
    }

    func refresh() {
        guard let editor, !isHidden else { return }
        let s = editor.selection
        baseOffset = s.isEmpty ? s.caret : s.range.lowerBound
        // Never read across a hole: stop at the end of the data range (segment) containing the caret.
        let limit = editor.layout.dataRanges.first(where: { $0.contains(baseOffset) })?.upperBound ?? editor.length
        let end = min(limit, baseOffset + 16)
        bytes = (try? editor.model.table.bytes(baseOffset..<max(baseOffset, end))) ?? []
        let opts = options
        rows = converters.map { c in
            let name = c.displayName
            switch c.decode(bytes, options: opts) {
            case let .value(v, w): return (name, v, c.isEditable && !editor.model.isReadOnly, c, w, false)
            case let .invalid(why): return (name, "Invalid: \(why)", c.isEditable && !editor.model.isReadOnly, c, 0, true)
            case let .insufficientBytes(n): return (name, "— (needs \(n) bytes)", false, c, 0, true)
            }
        }
        let mode: X86Mode = [X86Mode.bits16, .bits32, .bits64][x86Popup.indexOfSelectedItem]
        if let ins = decoder.decodeOne(bytes, mode: mode) {
            rows.append(("Disassembly (\(x86Popup.titleOfSelectedItem ?? ""))", "\(ins.text)  [\(ins.length) B: \(CopyFormats.hexString(bytes: ins.bytes))]", false, nil, ins.length, false))
        } else {
            rows.append(("Disassembly (\(x86Popup.titleOfSelectedItem ?? ""))", bytes.isEmpty ? "—" : "unsupported opcode (limited built-in decoder)", false, nil, 0, true))
        }
        let sel = table.selectedRow
        table.reloadData()
        if sel >= 0 && sel < rows.count { table.selectRowIndexes([sel], byExtendingSelection: false) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    /// "Type=Value" pairs for automation checks.
    func debugRows() -> String { rows.map { "\($0.name)=\($0.value)" }.joined(separator: " | ") }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let r = rows[row]
        let isType = tableColumn?.identifier.rawValue == "type"
        let id = NSUserInterfaceItemIdentifier(isType ? "typeCell" : "valueCell")
        let field: NSTextField
        if let f = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField { field = f } else {
            field = NSTextField(labelWithString: "")
            field.identifier = id
            field.lineBreakMode = .byTruncatingTail
            field.font = isType ? NSFont.systemFont(ofSize: 11) : NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            field.delegate = self
        }
        field.stringValue = isType ? r.name : r.value
        field.isEditable = !isType && r.editable
        field.isSelectable = true
        field.textColor = isType ? .secondaryLabelColor : (r.invalid ? .tertiaryLabelColor : .labelColor)
        field.tag = row
        field.toolTip = isType ? (r.converter.map { "\($0.displayName) — up to \($0.maxBytes) bytes\($0.usesByteOrder ? ", uses byte order" : "")\($0.isEditable ? "" : ", read-only")" } ?? "Read-only preview") : r.value
        field.setAccessibilityLabel(isType ? nil : r.name)
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // Keep the underlying bytes highlighted while reading a value.
        guard let editor else { return }
        let row = table.selectedRow
        guard row >= 0 && row < rows.count, rows[row].width > 0 else { editor.onLayoutChange?(); return }
        editor.inspectorHighlight = baseOffset..<min(editor.length, baseOffset + Int64(rows[row].width))
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let editor else { return }
        let row = field.tag
        guard row < rows.count, let conv = rows[row].converter, conv.isEditable else { return }
        let text = field.stringValue
        guard text != rows[row].value else { return }
        switch conv.encode(text, available: bytes, options: options) {
        case let .failure(e):
            NSSound.beep()
            onMessage?("\(conv.displayName): \(e.message)")
            refresh()
        case let .success(newBytes):
            // Replace the bytes of the current encoding (variable-width encodings may change length).
            let oldWidth: Int64
            if case let .value(_, w) = conv.decode(bytes, options: options) { oldWidth = Int64(w) } else { oldWidth = Int64(min(bytes.count, newBytes.count)) }
            let offset = baseOffset
            let sel = editor.selection
            editor.perform {
                _ = try editor.model.overwrite(at: offset, bytes: newBytes, replacingCount: max(oldWidth, conv.usesFixedWidth ? Int64(newBytes.count) : oldWidth),
                                              actionName: "Edit \(conv.displayName)", selection: sel, after: sel)
                return sel
            }
            refresh()
        }
        if (obj.userInfo?["NSTextMovement"] as? Int) == NSReturnTextMovement { onReturnFocus?() }
    }

    override func cancelOperation(_ sender: Any?) { onReturnFocus?() }
}

extension DataConverter {
    /// Fixed-width converters overwrite exactly their width; LEB128 may change the length.
    var usesFixedWidth: Bool { !identifier.hasSuffix("leb128") }
}
