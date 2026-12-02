import AppKit
import HexomenCore

enum Pane { case hex, text }

enum DisplayMode: Int, CaseIterable { case both, hexOnly, textOnly
    var title: String { ["Hex and Text", "Hex Only", "Text Only"][rawValue] }
}

enum OffsetRadix: Int, CaseIterable { case hex = 16, decimal = 10, octal = 8
    var title: String { switch self { case .hex: return "Hexadecimal"; case .decimal: return "Decimal"; case .octal: return "Octal" } }
    var short: String { switch self { case .hex: return "h"; case .decimal: return "d"; case .octal: return "o" } }
    var parserRadix: NumberParser.Radix { switch self { case .hex: return .hex; case .decimal: return .decimal; case .octal: return .octal } }
    func format(_ v: UInt64, digits: Int) -> String {
        var s = String(v, radix: rawValue, uppercase: true)
        if s.count < digits { s = String(repeating: "0", count: digits - s.count) + s }
        return s
    }
}

struct ViewOptions: Equatable {
    var bytesPerRow = 16
    var groupSize = 1
    var codePage: SingleByteCodePage = .windows1252
    var radix: OffsetRadix = .hex
    var displayMode: DisplayMode = .both
    var uppercaseHex = true
    var fontSize: CGFloat = 13
    var sectorSize = 512
}

/// A hex digit typed into the high nibble that has not been committed yet.
struct PendingNibble: Equatable {
    var offset: Int64
    var high: UInt8
}

/// Owns the editing state of one document view (caret, selection, pane, nibble, pending input) and
/// turns user intents into model transactions.
final class EditorController {
    let model: ByteDocumentModel
    var segments: [SegmentedRowLayout.Seg]? { didSet { rebuildLayout() } }
    var baseAddress: UInt64 = 0 { didSet { rebuildLayout() } }
    private(set) var layout: RowLayout
    var options = ViewOptions() { didSet { if options.bytesPerRow != oldValue.bytesPerRow { rebuildLayout() }; onLayoutChange?() } }

    private(set) var selection = ByteSelection(caret: 0)
    var pane: Pane = .hex { didSet { cancelPending(); onSelectionChange?() } }
    /// 0 = high nibble, 1 = low nibble (hex pane caret granularity).
    private(set) var nibble = 0
    private(set) var pending: PendingNibble?
    var mode: EditMode = .overwrite { didSet { cancelPending(); onSelectionChange?() } }

    /// Bytes highlighted while a Data Inspector row is selected.
    var inspectorHighlight: Range<Int64>? { didSet { if inspectorHighlight != oldValue { onLayoutChange?() } } }

    var onSelectionChange: (() -> Void)?
    var onLayoutChange: (() -> Void)?
    var onContentChange: ((Range<Int64>?) -> Void)?
    var onMessage: ((String) -> Void)?
    /// Asks the user to confirm extending the file; returns true to proceed.
    var confirmExtend: ((Int64, Int64) -> Bool)?

    init(model: ByteDocumentModel) {
        self.model = model
        layout = PlainRowLayout(length: model.length, bytesPerRow: 16)
        mode = model.length == 0 ? .insert : .overwrite
        model.selectionRestorer = { [weak self] s in self?.setSelection(s) }
        model.addObserver(self) { [weak self] range in
            guard let self else { return }
            if self.segments == nil && self.layout.length != model.length { self.rebuildLayout() }
            let s = self.selection.clamped(to: model.length)
            if s != self.selection { self.selection = s }
            self.onContentChange?(range)
            self.onSelectionChange?()
        }
    }

    func rebuildLayout() {
        if let segs = segments {
            layout = SegmentedRowLayout(segments: segs, bytesPerRow: options.bytesPerRow)
        } else {
            layout = PlainRowLayout(length: model.length, bytesPerRow: options.bytesPerRow, baseAddress: baseAddress)
        }
        onLayoutChange?()
    }

    var length: Int64 { model.length }
    var caret: Int64 { selection.active }

    // MARK: Selection

    func setSelection(_ s: ByteSelection, nibble n: Int = 0) {
        cancelPending()
        selection = s.clamped(to: length)
        nibble = selection.isEmpty ? n : 0
        onSelectionChange?()
    }

    func select(range: Range<Int64>) { setSelection(ByteSelection(range: range)) }

    func moveCaret(to offset: Int64, extend: Bool, nibble n: Int = 0) {
        let o = min(max(0, offset), length)
        if extend { setSelection(ByteSelection(anchor: selection.anchor, active: o)) }
        else { setSelection(ByteSelection(caret: o), nibble: n) }
    }

    /// Moves by `delta` bytes. Without extend, a non-empty selection collapses to the side moved toward.
    func moveBy(_ delta: Int64, extend: Bool) {
        if !extend && !selection.isEmpty && (delta == -1 || delta == 1) {
            moveCaret(to: delta < 0 ? selection.range.lowerBound : selection.range.upperBound, extend: false)
            return
        }
        let (r, o) = caret.addingReportingOverflow(delta)
        moveCaret(to: o ? (delta < 0 ? 0 : length) : r, extend: extend)
    }

    /// Moves up/down by rows, preserving the column when possible.
    func moveRows(_ rows: Int64, extend: Bool) {
        let pos = layout.position(of: caret)
        let target = pos.row + rows
        if target < 0 { moveCaret(to: 0, extend: extend, nibble: nibble); return }
        if target >= layout.rowCount { moveCaret(to: length, extend: extend); return }
        let n = nibble
        moveCaret(to: layout.nearestOffset(row: target, column: pos.column), extend: extend, nibble: extend ? 0 : n)
    }

    func moveToRowEdge(end: Bool, extend: Bool) {
        let pos = layout.position(of: caret)
        let info = layout.row(pos.row)
        let col = end ? info.endColumn : info.firstColumn
        var o = layout.nearestOffset(row: pos.row, column: col)
        // End lands on the last byte (like HxD) unless extending a selection.
        if end && !extend && o > info.offsetOfColumn0 + Int64(info.firstColumn) && o == info.offsetOfColumn0 + Int64(info.endColumn) { o -= 1 }
        moveCaret(to: o, extend: extend)
    }

    /// Option+Left/Right in the hex pane: move one nibble.
    func moveNibble(forward: Bool) {
        guard pane == .hex else { moveBy(forward ? 1 : -1, extend: false); return }
        cancelPending()
        let c = selection.isEmpty ? caret : selection.range.lowerBound
        if forward {
            if nibble == 0 && c < length { setSelection(ByteSelection(caret: c), nibble: 1) }
            else { setSelection(ByteSelection(caret: min(length, c + 1)), nibble: 0) }
        } else {
            if nibble == 1 { setSelection(ByteSelection(caret: c), nibble: 0) }
            else if c > 0 { setSelection(ByteSelection(caret: c - 1), nibble: 1) }
        }
    }

    func selectAll() { setSelection(ByteSelection(anchor: 0, active: length)) }

    // MARK: Typing

    func cancelPending() {
        if pending != nil { pending = nil; onSelectionChange?() }
    }

    private func report(_ error: Error) {
        NSSound.beep()
        onMessage?(userMessage(error))
    }

    /// Handles a typed hex digit. First digit of a byte previews, second commits one undo unit.
    func typeHexDigit(_ d: UInt8) {
        guard !model.isReadOnly else { report(EditError.readOnly); return }
        let start = selection.isEmpty ? caret : selection.range.lowerBound
        if let p = pending {
            let value = p.high << 4 | d
            pending = nil
            commitByte(value, at: p.offset)
            return
        }
        if nibble == 1 && selection.isEmpty && mode == .overwrite, let old = model.byte(at: start) {
            commitByte((old & 0xF0) | d, at: start)
            return
        }
        if mode == .overwrite && model.isFixedSize && start >= length { report(EditError.fixedSize(oldLength: length, newLength: length + 1)); return }
        pending = PendingNibble(offset: start, high: d)
        onSelectionChange?()
    }

    private func commitByte(_ value: UInt8, at offset: Int64) {
        do {
            let sel = selection
            let caretForEdit = sel.isEmpty ? offset : sel.range.lowerBound
            let after = try model.typeByte(value, at: caretForEdit, mode: mode, selection: sel)
            selection = after.clamped(to: length)
            nibble = 0
            onSelectionChange?()
        } catch { report(error) }
    }

    /// Characters typed into the text pane are encoded with the current code page.
    func typeText(_ s: String) {
        guard !model.isReadOnly else { report(EditError.readOnly); return }
        cancelPending()
        for ch in s {
            guard let b = options.codePage.encode(ch) else {
                NSSound.beep()
                onMessage?("“\(ch)” cannot be represented in \(options.codePage.displayName). Choose another encoding in View ▸ Character Encoding, or type in the hex pane.")
                return
            }
            commitByte(b, at: selection.isEmpty ? caret : selection.range.lowerBound)
        }
    }

    func deleteBackward() {
        cancelPending()
        do {
            if !selection.isEmpty { selection = try model.deleteSelection(selection) }
            else if mode == .insert { guard caret > 0 else { return }; selection = try model.deleteByte(at: caret, backward: true, selection: selection) }
            else { moveBy(-1, extend: false); return }
            onSelectionChange?()
        } catch { report(error) }
    }

    func deleteForward() {
        cancelPending()
        do {
            if !selection.isEmpty { selection = try model.deleteSelection(selection) }
            else {
                guard caret < length else { return }
                selection = try model.deleteByte(at: caret, backward: false, selection: selection)
            }
            onSelectionChange?()
        } catch { report(error) }
    }

    // MARK: Clipboard

    func selectedBytes(limit: Int64 = 512 << 20) throws -> [UInt8]? {
        let r = selection.range
        guard !r.isEmpty else { return nil }
        guard r.length <= limit else {
            onMessage?("The selection is too large for the clipboard (\(r.length) bytes). Use File ▸ Save Selection As… instead.")
            return nil
        }
        return try model.table.bytes(r)
    }

    func copy() {
        do {
            guard let bytes = try selectedBytes() else { NSSound.beep(); return }
            ClipboardService.write(bytes: bytes, textRepresentation: pane == .hex ? .hex : .decoded(options.codePage))
        } catch { report(error) }
    }

    func cut() {
        guard !selection.isEmpty else { NSSound.beep(); return }
        copy()
        do { selection = try model.deleteSelection(selection); onSelectionChange?() } catch { report(error) }
    }

    /// Bytes to paste: raw bytes from Hexomen, else external text interpreted according to the pane.
    func pasteboardPayload() -> [UInt8]? {
        switch ClipboardService.read(forHexPane: pane == .hex, codePage: options.codePage) {
        case let .success(b): return b
        case let .failure(e): NSSound.beep(); onMessage?(e.message); return nil
        }
    }

    func pasteInsert() {
        cancelPending()
        guard let payload = pasteboardPayload(), !payload.isEmpty else { return }
        do { selection = try model.pasteInsert(payload, selection: selection); onSelectionChange?() } catch { report(error) }
    }

    func pasteWrite() {
        cancelPending()
        guard let payload = pasteboardPayload(), !payload.isEmpty else { return }
        let newLen = model.pasteWriteResultLength(payload.count, selection: selection)
        var allow = false
        if newLen > length && !model.isFixedSize {
            allow = confirmExtend?(length, newLen) ?? false
            if !allow { return }
        }
        do { selection = try model.pasteWrite(payload, selection: selection, allowExtend: allow); onSelectionChange?() } catch { report(error) }
    }

    /// Performs an arbitrary model command with consistent error reporting.
    func perform(_ body: () throws -> ByteSelection?) {
        cancelPending()
        do { if let s = try body() { selection = s.clamped(to: length); onSelectionChange?() } } catch { report(error) }
    }

    // MARK: Bookmarks

    func setBookmark(_ i: Int) {
        if model.bookmarks[i] == caret { model.setBookmark(i, at: nil); onMessage?("Bookmark \(i) removed.") }
        else { model.setBookmark(i, at: caret); onMessage?("Bookmark \(i) set at \(formatOffset(caret)).") }
    }

    func gotoBookmark(_ i: Int) {
        guard let o = model.bookmarks[i] else { NSSound.beep(); onMessage?("Bookmark \(i) is not set. Use ⇧⌘\(i) to set it."); return }
        moveCaret(to: o, extend: false)
    }

    // MARK: Formatting

    var addressDigits: Int {
        let maxA = max(layout.maxAddress, 1)
        let digits = String(maxA, radix: options.radix.rawValue).count
        return max(8, digits)
    }

    func formatOffset(_ o: Int64) -> String {
        options.radix.format(layout.address(of: o), digits: addressDigits)
    }
}
