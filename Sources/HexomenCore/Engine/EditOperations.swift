import Foundation

public enum EditMode: Sendable { case overwrite, insert }

/// High-level editing commands expressed as model transactions. Each returns the selection to show afterwards.
public extension ByteDocumentModel {

    /// Paste Insert (⌘V): with a selection, replaces it; otherwise splices at the caret.
    @discardableResult
    func pasteInsert(_ payload: [UInt8], selection: ByteSelection) throws -> ByteSelection {
        let r = selection.range
        let after = ByteSelection(caret: r.lowerBound + Int64(payload.count))
        try perform([EditStep(range: r, content: .bytes(payload), bookmarks: .removeReplaced)],
                    actionName: "Paste Insert", selectionBefore: selection, selectionAfter: after)
        return after
    }

    /// Size that a Paste Write would produce (used to ask before extending the file).
    func pasteWriteResultLength(_ payloadCount: Int, selection: ByteSelection) -> Int64 {
        let start = selection.range.lowerBound
        return max(length, start + Int64(payloadCount))
    }

    /// Paste Write (⌘B): overwrites exactly `payload.count` bytes starting at the lowest selected offset
    /// (or the caret). A shorter payload leaves the remaining selected bytes intact. Extending past EOF
    /// requires `allowExtend` (the UI asks first); fixed-size mode rejects any extension.
    @discardableResult
    func pasteWrite(_ payload: [UInt8], selection: ByteSelection, allowExtend: Bool) throws -> ByteSelection {
        let start = selection.range.lowerBound
        let end = start + Int64(payload.count)
        if end > length {
            if isFixedSize { throw EditError.fixedSize(oldLength: length, newLength: end) }
            if !allowExtend { throw EditError.wouldExtend(newLength: end) }
        }
        let r = start..<min(end, length)
        let after = ByteSelection(caret: end)
        try perform([EditStep(range: r, content: .bytes(payload), bookmarks: .keepOverwritten)],
                    actionName: "Paste Write", selectionBefore: selection, selectionAfter: after)
        return after
    }

    /// Deletes the selection (Cut/Delete).
    @discardableResult
    func deleteSelection(_ selection: ByteSelection) throws -> ByteSelection {
        let r = selection.range
        guard !r.isEmpty else { throw EditError.nothingSelected }
        let after = ByteSelection(caret: r.lowerBound)
        try perform([EditStep(range: r, content: .none, bookmarks: .removeReplaced)],
                    actionName: "Delete", selectionBefore: selection, selectionAfter: after)
        return after
    }

    /// Deletes one byte before (backspace) or at (forward delete) the caret in insert mode.
    @discardableResult
    func deleteByte(at caret: Int64, backward: Bool, selection: ByteSelection) throws -> ByteSelection {
        let r: Range<Int64> = backward ? (caret - 1)..<caret : caret..<(caret + 1)
        guard r.lowerBound >= 0, r.upperBound <= length else { throw EditError.outOfBounds }
        let after = ByteSelection(caret: r.lowerBound)
        try perform([EditStep(range: r, content: .none, bookmarks: .removeReplaced)],
                    actionName: "Delete", selectionBefore: selection, selectionAfter: after)
        return after
    }

    /// Fills exactly `range` with a repeating pattern; the final repetition is truncated.
    @discardableResult
    func fill(_ range: Range<Int64>, pattern: [UInt8], selection: ByteSelection) throws -> ByteSelection {
        guard !pattern.isEmpty else { throw EditError.emptyPattern }
        guard !range.isEmpty else { throw EditError.nothingSelected }
        let after = ByteSelection(range: range)
        try perform([EditStep(range: range, content: .pattern(pattern, count: range.length), bookmarks: .keepOverwritten)],
                    actionName: "Fill Selection", selectionBefore: selection, selectionAfter: after)
        return after
    }

    /// Inserts `count` bytes of a repeating pattern at `offset`.
    @discardableResult
    func insertBytes(at offset: Int64, count: Int64, pattern: [UInt8], selection: ByteSelection) throws -> ByteSelection {
        guard count > 0 else { throw EditError.invalidCount }
        guard !pattern.isEmpty else { throw EditError.emptyPattern }
        guard offset >= 0, offset <= length else { throw EditError.outOfBounds }
        let after = ByteSelection(range: offset..<(offset + count))
        try perform([EditStep(range: offset..<offset, content: .pattern(pattern, count: count), bookmarks: .removeReplaced)],
                    actionName: "Insert Bytes", selectionBefore: selection, selectionAfter: after)
        return after
    }

    /// Writes `bytes` at `offset` (inspector edits, typed bytes). Overwrites existing bytes and, if the
    /// range ends past EOF, extends the file (rejected in fixed-size mode).
    @discardableResult
    func overwrite(at offset: Int64, bytes: [UInt8], replacingCount: Int64? = nil, actionName: String, selection: ByteSelection, after: ByteSelection) throws -> PieceTable {
        let n = replacingCount ?? Int64(bytes.count)
        let r = offset..<min(length, offset + n)
        return try perform([EditStep(range: r, content: .bytes(bytes), bookmarks: .keepOverwritten)],
                           actionName: actionName, selectionBefore: selection, selectionAfter: after)
    }

    /// Commits one typed byte (a completed nibble pair, or a character in the text pane).
    @discardableResult
    func typeByte(_ value: UInt8, at caret: Int64, mode: EditMode, selection: ByteSelection) throws -> ByteSelection {
        let after = ByteSelection(caret: (mode == .insert && !selection.isEmpty ? selection.range.lowerBound : caret) + 1)
        switch mode {
        case .insert:
            let r = selection.isEmpty ? caret..<caret : selection.range
            try perform([EditStep(range: r, content: .bytes([value]), bookmarks: .removeReplaced)],
                        actionName: "Typing", selectionBefore: selection, selectionAfter: after)
        case .overwrite:
            if caret >= length && isFixedSize { throw EditError.fixedSize(oldLength: length, newLength: length + 1) }
            let r = caret..<min(caret + 1, length)
            try perform([EditStep(range: r, content: .bytes([value]), bookmarks: .keepOverwritten)],
                        actionName: "Typing", selectionBefore: selection, selectionAfter: after)
        }
        return after
    }

    /// Reads the byte at `offset` from the current revision.
    func byte(at offset: Int64) -> UInt8? {
        guard offset >= 0, offset < length else { return nil }
        return try? table.bytes(offset..<(offset + 1)).first
    }
}
