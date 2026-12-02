import Foundation

/// Caret/selection state. `anchor` and `active` are byte boundaries (0...length). The selected range is
/// the half-open range between them; a zero-length selection is a caret at `active`.
public struct ByteSelection: Equatable, Sendable {
    public var anchor: Int64
    public var active: Int64
    public init(anchor: Int64, active: Int64) { self.anchor = anchor; self.active = active }
    public init(caret: Int64) { anchor = caret; active = caret }
    public init(range: Range<Int64>) { anchor = range.lowerBound; active = range.upperBound }
    public var range: Range<Int64> { min(anchor, active)..<max(anchor, active) }
    public var isEmpty: Bool { anchor == active }
    public var caret: Int64 { active }
    /// Inclusive end for display (HxD convention); nil when empty.
    public var inclusiveEnd: Int64? { isEmpty ? nil : range.upperBound - 1 }
    public func clamped(to length: Int64) -> ByteSelection {
        ByteSelection(anchor: min(max(0, anchor), length), active: min(max(0, active), length))
    }
}

public enum EditError: Error, Equatable, CustomStringConvertible {
    case readOnly
    case fixedSize(oldLength: Int64, newLength: Int64)
    case outOfBounds
    case emptyPattern
    case invalidCount
    case wouldExtend(newLength: Int64)
    case nothingSelected
    case sizeOverflow

    public var description: String {
        switch self {
        case .readOnly: return "The document is read-only."
        case let .fixedSize(o, n): return "Fixed-size mode is on: this operation would change the size from \(o) to \(n) bytes and was rejected. Turn off “Lock File Size” to allow it."
        case .outOfBounds: return "The range is outside the document."
        case .emptyPattern: return "The pattern is empty."
        case .invalidCount: return "The byte count must be greater than zero."
        case let .wouldExtend(n): return "This operation would extend the file to \(n) bytes."
        case .nothingSelected: return "Nothing is selected."
        case .sizeOverflow: return "The resulting size is too large."
        }
    }
}

/// The content placed by a transaction.
public enum EditContent {
    case bytes([UInt8])
    case pattern([UInt8], count: Int64)
    case pieces([Piece])     // e.g. copied from another revision
    case none

    var length: Int64 {
        switch self {
        case let .bytes(b): return Int64(b.count)
        case let .pattern(_, c): return c
        case let .pieces(p): return p.reduce(0) { $0 + $1.length }
        case .none: return 0
        }
    }
}

/// How bookmarks inside a replaced range are treated.
public enum BookmarkPolicy { case keepOverwritten, removeReplaced }

/// One primitive change within a transaction. Several primitives may be applied as one undo unit.
public struct EditStep {
    public var range: Range<Int64>
    public var content: EditContent
    public var bookmarks: BookmarkPolicy
    public init(range: Range<Int64>, content: EditContent, bookmarks: BookmarkPolicy) {
        self.range = range; self.content = content; self.bookmarks = bookmarks
    }
}

/// The authoritative byte model of one document: the current revision, undo history, bookmarks
/// and the size lock. All mutations go through `perform(_:)`.
public final class ByteDocumentModel {
    public private(set) var table: PieceTable
    public private(set) var baseline: BaseSource?
    public let addStore: AddStore
    /// Increments on every content change, including undo/redo.
    public private(set) var revision: Int = 0
    public var isReadOnly = false
    public var isFixedSize = false
    /// Ten numbered bookmarks (0...9).
    public private(set) var bookmarks: [Int: Int64] = [:]
    public var undoManager: UndoManager?
    private var savedRoot: PieceTable

    /// Called after every content change with the affected range in the *new* revision (nil = everything).
    public var onChange: ((Range<Int64>?) -> Void)?
    public var onBookmarksChange: (() -> Void)?
    /// Restores the caret/selection after undo and redo when a transaction did not supply its own handler.
    public var selectionRestorer: ((ByteSelection) -> Void)?
    private var observers: [(owner: () -> AnyObject?, block: (Range<Int64>?) -> Void)] = []

    /// Adds a content observer that lives as long as `owner` (for secondary views such as compare).
    public func addObserver(_ owner: AnyObject, _ block: @escaping (Range<Int64>?) -> Void) {
        observers.append(({ [weak owner] in owner }, block))
    }

    private func notify(_ r: Range<Int64>?) {
        onChange?(r)
        observers.removeAll { $0.owner() == nil }
        for o in observers { o.block(r) }
    }

    public init(baseline: BaseSource?, addStore: AddStore = AddStore(), undoManager: UndoManager? = nil) {
        self.baseline = baseline
        self.addStore = addStore
        self.undoManager = undoManager
        table = baseline.map { PieceTable(source: $0) } ?? PieceTable()
        savedRoot = table
    }

    public convenience init(bytes: [UInt8]) {
        self.init(baseline: MemoryByteSource(bytes))
    }

    public var length: Int64 { table.count }
    public var isDirty: Bool { !table.isSameRevision(as: savedRoot) }

    /// A stable snapshot of the current revision for background jobs.
    public func snapshot() -> (table: PieceTable, revision: Int) { (table, revision) }

    // MARK: Transactions

    public struct State {
        let table: PieceTable
        let bookmarks: [Int: Int64]
    }

    /// Applies steps in order as a single undo unit. Each step's range is interpreted against the
    /// revision produced by the previous step. Throws without changing anything if any rule fails.
    @discardableResult
    public func perform(_ steps: [EditStep], actionName: String,
                        selectionBefore: ByteSelection? = nil,
                        selectionAfter: ByteSelection? = nil,
                        onSelection: ((ByteSelection) -> Void)? = nil) throws -> PieceTable {
        if isReadOnly { throw EditError.readOnly }
        var t = table
        var marks = bookmarks
        var changedLow = Int64.max, changedHigh: Int64 = 0
        for step in steps {
            guard step.range.lowerBound >= 0, step.range.upperBound <= t.count else { throw EditError.outOfBounds }
            let newLen = step.content.length
            let (resultLen, o) = (t.count - step.range.length).addingReportingOverflow(newLen)
            if o { throw EditError.sizeOverflow }
            if isFixedSize && newLen != step.range.length { throw EditError.fixedSize(oldLength: table.count, newLength: resultLen) }
            let pieces = try makePieces(step.content)
            t = t.replacing(step.range, with: pieces)
            marks = Self.adjust(marks, range: step.range, newLength: newLen, policy: step.bookmarks)
            changedLow = min(changedLow, step.range.lowerBound)
            changedHigh = max(changedHigh, step.range.lowerBound + max(newLen, step.range.length))
        }
        if isFixedSize && t.count != table.count { throw EditError.fixedSize(oldLength: table.count, newLength: t.count) }
        let before = State(table: table, bookmarks: bookmarks)
        let after = State(table: t, bookmarks: marks)
        apply(after, changed: changedLow == .max ? nil : changedLow..<max(changedLow, changedHigh))
        registerUndo(from: after, to: before, name: actionName, selection: selectionBefore, redoSelection: selectionAfter, onSelection: onSelection)
        return t
    }

    private func registerUndo(from current: State, to target: State, name: String,
                              selection: ByteSelection?, redoSelection: ByteSelection?,
                              onSelection: ((ByteSelection) -> Void)?) {
        guard let um = undoManager else { return }
        let openGroup = um.groupingLevel == 0 && !um.groupsByEvent && !um.isUndoing && !um.isRedoing
        if openGroup { um.beginUndoGrouping() }
        defer { if openGroup { um.endUndoGrouping() } }
        um.registerUndo(withTarget: self) { model in
            model.apply(target, changed: nil)
            if let s = selection { (onSelection ?? model.selectionRestorer)?(s.clamped(to: model.length)) }
            model.registerUndo(from: target, to: current, name: name, selection: redoSelection, redoSelection: selection, onSelection: onSelection)
        }
        um.setActionName(name)
    }

    private func apply(_ s: State, changed: Range<Int64>?) {
        let marksChanged = s.bookmarks != bookmarks
        table = s.table
        bookmarks = s.bookmarks
        revision += 1
        notify(changed)
        if marksChanged { onBookmarksChange?() }
    }

    private func makePieces(_ content: EditContent) throws -> [Piece] {
        switch content {
        case let .bytes(b):
            guard !b.isEmpty else { return [] }
            let start = try addStore.append(b)
            return [Piece(source: .added(addStore), start: start, length: Int64(b.count))]
        case let .pattern(p, c):
            guard !p.isEmpty else { throw EditError.emptyPattern }
            guard c > 0 else { return [] }
            if p.count == 1 || c >= Int64(p.count) * 4 {
                return [Piece(source: .pattern(PatternBytes(p)), start: 0, length: c)]
            }
            var bytes = [UInt8](); bytes.reserveCapacity(Int(c))
            for i in 0..<Int(c) { bytes.append(p[i % p.count]) }
            return try makePieces(.bytes(bytes))
        case let .pieces(p): return p
        case .none: return []
        }
    }

    static func adjust(_ marks: [Int: Int64], range: Range<Int64>, newLength: Int64, policy: BookmarkPolicy) -> [Int: Int64] {
        var out: [Int: Int64] = [:]
        let delta = newLength - range.length
        for (k, b) in marks {
            if b < range.lowerBound { out[k] = b }
            else if b >= range.upperBound {
                // Pure insertion at a bookmarked byte moves the bookmark with its byte.
                out[k] = b + delta
            } else {
                // Inside the replaced range.
                if policy == .keepOverwritten && b - range.lowerBound < newLength { out[k] = b }
            }
        }
        return out
    }

    // MARK: Bookmarks

    public func setBookmark(_ index: Int, at offset: Int64?) {
        precondition((0...9).contains(index))
        let old = bookmarks
        var n = bookmarks
        n[index] = offset
        guard n != old else { return }
        bookmarks = n
        onBookmarksChange?()
        guard let um = undoManager else { return }
        let openGroup = um.groupingLevel == 0 && !um.groupsByEvent
        if openGroup { um.beginUndoGrouping() }
        um.registerUndo(withTarget: self) { m in m.restoreBookmarks(old, redo: n) }
        um.setActionName("Bookmark")
        if openGroup { um.endUndoGrouping() }
    }

    private func restoreBookmarks(_ marks: [Int: Int64], redo: [Int: Int64]) {
        bookmarks = marks
        onBookmarksChange?()
        undoManager?.registerUndo(withTarget: self) { m in m.restoreBookmarks(redo, redo: marks) }
    }

    // MARK: Persistence hooks

    /// Marks the current revision as saved (dirty = false).
    public func markSaved() { savedRoot = table }

    /// Marks a specific (possibly older) revision as the one on disk, e.g. when edits happened during a save.
    public func markSaved(as revisionTable: PieceTable) { savedRoot = revisionTable }

    /// After saving to a new file, rebases the document on the new file as its baseline so change
    /// marks reset. Existing undo states keep referencing the old (still open) source.
    public func rebase(on newBaseline: BaseSource) {
        precondition(newBaseline.length == table.count)
        baseline = newBaseline
        table = PieceTable(source: newBaseline)
        savedRoot = table
        revision += 1
        notify(nil)
    }

    /// Replaces the whole content (e.g. revert / reload after external change) and clears undo.
    public func reset(baseline newBaseline: BaseSource?) {
        baseline = newBaseline
        table = newBaseline.map { PieceTable(source: $0) } ?? PieceTable()
        savedRoot = table
        bookmarks = bookmarks.filter { $0.value <= table.count }
        undoManager?.removeAllActions(withTarget: self)
        revision += 1
        notify(nil)
    }

    public func changedRanges() -> [Range<Int64>] { table.changedRanges(baseline: baseline) }
}
