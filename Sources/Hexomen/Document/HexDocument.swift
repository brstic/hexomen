import AppKit
import HexomenCore

/// One open binary document. Bytes are never loaded as a whole: the original file is read through a
/// `FileByteSource` and edits live in the model's piece tree.
final class HexDocument: NSDocument {
    private(set) var model: ByteDocumentModel!
    private(set) var editor: EditorController!
    private(set) var fileSource: FileByteSource?
    /// For imported/addressed documents (Intel HEX, S-record, memory snapshots).
    var addressedSegments: [SegmentedRowLayout.Seg]?
    var importedStartAddress: UInt64?
    var importedHeader: [UInt8]?
    var importFormatName: String?
    var isDeviceDocument = false
    var displayNameOverride: String?
    private var lastKnownIdentity: (size: Int64, inode: UInt64, mtime: TimeInterval)?
    private var externalChangeAlertShown = false

    override init() {
        super.init()
        hasUndoManager = true
        configure(baseline: nil)
    }

    private func configure(baseline: BaseSource?) {
        let m = ByteDocumentModel(baseline: baseline, undoManager: undoManager)
        model = m
        let e = EditorController(model: m)
        e.options = Preferences.viewOptions()
        editor = e
    }

    override class var autosavesInPlace: Bool { false }
    override class var autosavesDrafts: Bool { false }
    override class var preservesVersions: Bool { false }
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { true }
    override class var readableTypes: [String] { ["public.data", "public.item"] }
    override class var writableTypes: [String] { ["public.data"] }
    override class func isNativeType(_ type: String) -> Bool { true }
    override func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] { ["public.data"] }
    override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? {
        fileURL?.pathExtension.isEmpty == false ? fileURL?.pathExtension : nil
    }
    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.allowsOtherFileTypes = true
        savePanel.isExtensionHidden = false
        return true
    }

    /// Dirty state comes from the byte model: the current revision differs from the one on disk.
    /// (Undo back to the saved revision is clean again; edits during an async save stay dirty.)
    override var isDocumentEdited: Bool { model?.isDirty ?? false }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        let edited = isDocumentEdited
        windowControllers.forEach { $0.setDocumentEdited(edited) }
    }

    override var displayName: String! {
        get { displayNameOverride ?? super.displayName }
        set { super.displayName = newValue }
    }

    override func close() {
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
        super.close()
    }

    override func makeWindowControllers() {
        addWindowController(DocumentWindowController(document: self))
    }

    // MARK: Reading

    private var scopedURL: URL?

    override func read(from url: URL, ofType typeName: String) throws {
        // Sandboxed builds: keep security-scoped access for the whole document lifetime (balanced in close()).
        if scopedURL == nil, url.startAccessingSecurityScopedResource() { scopedURL = url }
        let src = try FileByteSource(url: url)
        fileSource = src
        configure(baseline: src)
        isDeviceDocument = src.isDevice
        model.isReadOnly = src.isDevice || access(url.path, W_OK) != 0
        if !src.isDevice && UserDefaults.standard.bool(forKey: Preferences.lockBinSize) && url.pathExtension.lowercased() == "bin" {
            model.isFixedSize = true
        }
        if src.isDevice { editor.options.sectorSize = src.blockSize }
        lastKnownIdentity = src.currentFileIdentity()
    }

    /// Creates an untitled document over an addressed image (import).
    static func makeAddressed(image: AddressedImage, name: String, format: String) -> HexDocument {
        let doc = HexDocument()
        var bytes: [UInt8] = []
        var segs: [SegmentedRowLayout.Seg] = []
        for s in image.segments {
            segs.append(.init(address: s.address, offset: Int64(bytes.count), length: Int64(s.bytes.count)))
            bytes += s.bytes
        }
        doc.configure(baseline: MemoryByteSource(bytes))
        doc.addressedSegments = segs
        doc.importedStartAddress = image.startAddress
        doc.importedHeader = image.header
        doc.importFormatName = format
        doc.displayNameOverride = name
        // Addressed documents keep their segment map, so their size is fixed.
        doc.model.isFixedSize = true
        doc.editor.segments = segs
        doc.editor.mode = .overwrite
        return doc
    }

    /// Creates a read-only document over pieces of a file (memory snapshot regions).
    static func makeSnapshot(source: FileByteSource, regions: [MemoryRegion], name: String) -> HexDocument {
        let doc = HexDocument()
        var table = PieceTable()
        var segs: [SegmentedRowLayout.Seg] = []
        var off: Int64 = 0
        for r in regions where r.fileLength > 0 {
            table = table.replacing(off..<off, with: [Piece(source: .base(source), start: r.fileOffset, length: r.fileLength)])
            segs.append(.init(address: r.address, offset: off, length: r.fileLength))
            off += r.fileLength
        }
        doc.configure(baseline: source)
        doc.model.replaceContentForSnapshot(table)
        doc.model.isReadOnly = true
        doc.model.isFixedSize = true
        doc.addressedSegments = segs
        doc.editor.segments = segs
        doc.displayNameOverride = name
        doc.importFormatName = "Memory snapshot"
        return doc
    }

    /// An addressed image built from the current content and segment map.
    func currentAddressedImage() throws -> AddressedImage {
        guard let segs = addressedSegments else {
            return AddressedImage(segments: [Segment(address: editor.baseAddress, bytes: try model.table.bytes(0..<model.length))])
        }
        return AddressedImage(segments: try segs.map { Segment(address: $0.address, bytes: try model.table.bytes($0.offset..<($0.offset + $0.length))) },
                              startAddress: importedStartAddress, header: importedHeader)
    }

    // MARK: Saving

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        if addressedSegments != nil && saveOperation != .autosaveElsewhereOperation {
            completionHandler(NSError(domain: "Hexomen", code: 2, userInfo: [NSLocalizedDescriptionKey: "This document contains addressed segments with gaps.",
                                                                              NSLocalizedRecoverySuggestionErrorKey: "Use File ▸ Export ▸ Intel HEX, Motorola S-record or Raw Binary (Flatten Segments) to save it."]))
            return
        }
        performSave(to: url, saveOperation: saveOperation, hardLinks: .ask, completionHandler: completionHandler)
    }

    private func performSave(to url: URL, saveOperation: NSDocument.SaveOperationType, hardLinks: HardLinkPolicy,
                             completionHandler: @escaping (Error?) -> Void) {
        let snap = model.snapshot()
        var options = SaveOptions()
        options.hardLinks = hardLinks
        options.makeBackup = UserDefaults.standard.bool(forKey: Preferences.makeBackups)
        let wc = windowControllers.first as? DocumentWindowController
        // Changing the file at the current URL while we read from it is handled by the atomic swap:
        // our open descriptor keeps the old inode alive for undo.
        JobRunner.run(title: "Saving “\(url.lastPathComponent)”", owner: wc, work: { cancel, progress in
            try SaveEngine.save(snap.table, to: url, options: options, cancel: cancel, progress: progress)
        }, completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case let .failure(SaveError.hardLinkDecisionRequired(n)):
                let alert = NSAlert()
                alert.messageText = "“\(url.lastPathComponent)” has \(n) hard links."
                alert.informativeText = "Replacing the file breaks the link: the other names keep the old content. Writing in place keeps all names connected, but is not atomic and clears this document’s undo history."
                alert.addButton(withTitle: "Replace (Break Link)")
                alert.addButton(withTitle: "Write in Place")
                alert.addButton(withTitle: "Cancel")
                let resp = alert.runModal()
                switch resp {
                case .alertFirstButtonReturn: self.performSave(to: url, saveOperation: saveOperation, hardLinks: .replaceBreakingLink, completionHandler: completionHandler)
                case .alertSecondButtonReturn: self.performSave(to: url, saveOperation: saveOperation, hardLinks: .writeInPlace, completionHandler: completionHandler)
                default: completionHandler(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
                }
            case let .failure(e):
                // Dirty state and undo history are untouched on failure.
                completionHandler(NSError(domain: "Hexomen", code: 1, userInfo: [NSLocalizedDescriptionKey: "The document could not be saved.",
                                                                                  NSLocalizedRecoverySuggestionErrorKey: userMessage(e)]))
            case let .success(outcome):
                if saveOperation == .saveToOperation {
                    completionHandler(nil) // a copy: the open document is unchanged
                    return
                }
                let unchangedDuringSave = self.model.revision == snap.revision
                do {
                    let newSource = try FileByteSource(url: url)
                    if outcome.baselineInvalidated {
                        self.model.reset(baseline: newSource)
                        self.undoManager?.removeAllActions()
                    } else if unchangedDuringSave {
                        self.model.rebase(on: newSource)
                    } else {
                        // Edited during save: keep later edits; the written revision is what is on disk.
                        self.model.markSaved(as: snap.table)
                    }
                    self.fileSource = newSource
                    self.lastKnownIdentity = newSource.currentFileIdentity()
                    self.model.isReadOnly = false
                } catch {
                    self.model.markSaved()
                }
                self.fileURL = url
                self.fileType = "public.data"
                self.fileModificationDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if unchangedDuringSave || outcome.baselineInvalidated { self.updateChangeCount(.changeCleared) }
                self.displayNameOverride = nil
                self.windowControllers.forEach { $0.synchronizeWindowTitleWithDocumentName() }
                (self.windowControllers.first as? DocumentWindowController)?.contentDidChange(nil)
                completionHandler(nil)
            }
        })
    }

    override func data(ofType typeName: String) throws -> Data {
        // Not used: saving streams through SaveEngine. Kept for API completeness (small documents only).
        guard model.length < 64 << 20 else { throw NSError(domain: "Hexomen", code: 3) }
        return Data(try model.table.bytes(0..<model.length))
    }

    // MARK: External changes

    override func presentedItemDidChange() {
        super.presentedItemDidChange()
        DispatchQueue.main.async { self.checkExternalChange() }
    }

    func checkExternalChange() {
        guard let src = fileSource, !isDeviceDocument, !externalChangeAlertShown else { return }
        let now = src.currentFileIdentity()
        guard let old = lastKnownIdentity else { return }
        guard now == nil || now!.size != old.size || now!.inode != old.inode || abs(now!.mtime - old.mtime) > 0.0001 else { return }
        externalChangeAlertShown = true
        defer { externalChangeAlertShown = false }
        let alert = NSAlert()
        if now == nil {
            alert.messageText = "“\(src.url.lastPathComponent)” was moved or deleted by another application."
            alert.informativeText = "Hexomen still has the original bytes open. Save As to keep a copy."
            alert.addButton(withTitle: "OK")
            lastKnownIdentity = nil
            alert.runModal()
            return
        }
        alert.messageText = "“\(src.url.lastPathComponent)” was changed by another application."
        let truncated = now!.inode == old.inode && now!.size < src.length
        alert.informativeText = (isDocumentEdited ? "You have unsaved changes. Reloading discards them. " : "")
            + (truncated ? "The file was truncated in place; bytes past \(now!.size) can no longer be read and are shown as ??." : "")
        alert.addButton(withTitle: "Reload")
        alert.addButton(withTitle: "Keep My Version")
        if alert.runModal() == .alertFirstButtonReturn, let url = fileURL {
            do {
                let s = try FileByteSource(url: url)
                fileSource = s
                model.reset(baseline: s)
                undoManager?.removeAllActions()
                updateChangeCount(.changeCleared)
                lastKnownIdentity = s.currentFileIdentity()
            } catch { presentError(error) }
        } else {
            lastKnownIdentity = now
        }
    }

    // MARK: Printing

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let wc = windowControllers.first as? DocumentWindowController
        let range = (wc?.editor.selection.isEmpty ?? true) ? 0..<model.length : wc!.editor.selection.range
        let view = HexPrintView(document: self, range: range, printInfo: printInfo)
        let op = NSPrintOperation(view: view, printInfo: printInfo)
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        op.jobTitle = displayName
        op.printPanel.options.insert([.showsPreview, .showsPageRange, .showsCopies, .showsPaperSize, .showsOrientation])
        op.printPanel.addAccessoryController(PrintAccessoryController(view: view))
        return op
    }
}

extension ByteDocumentModel {
    /// Replaces the content without undo (used once when constructing snapshot documents).
    func replaceContentForSnapshot(_ t: PieceTable) {
        let um = undoManager
        undoManager = nil
        let wasRO = isReadOnly, wasFS = isFixedSize
        isReadOnly = false; isFixedSize = false
        _ = try? perform([EditStep(range: 0..<length, content: .pieces(t.pieces(in: 0..<t.count)), bookmarks: .removeReplaced)], actionName: "Load")
        isReadOnly = wasRO; isFixedSize = wasFS
        markSaved()
        undoManager = um
    }
}
