import AppKit
import HexomenCore

extension HexEditorView: NSMenuItemValidation {
    @objc func copy(_ sender: Any?) { editor.copy() }
    @objc func cut(_ sender: Any?) { editor.cut(); ensureCaretVisible() }
    @objc func paste(_ sender: Any?) { editor.pasteInsert(); ensureCaretVisible() }
    @objc func delete(_ sender: Any?) { if editor.selection.isEmpty { editor.deleteForward() } else { editor.deleteBackward() }; ensureCaretVisible() }
    @objc override func selectAll(_ sender: Any?) { editor.selectAll(); needsDisplay = true }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let editor else { return false }
        let hasSel = !editor.selection.isEmpty
        let writable = !editor.model.isReadOnly
        switch item.action {
        case #selector(copy(_:)): return hasSel
        case #selector(cut(_:)), #selector(delete(_:)): return hasSel && writable && !editor.model.isFixedSize
        case #selector(paste(_:)):
            let pb = NSPasteboard.general
            return writable && !editor.model.isFixedSize && (pb.data(forType: .hexomenRaw) != nil || pb.string(forType: .string) != nil)
        default:
            // Defer the rest to the window controller (next responder).
            if let wc = window?.windowController as? NSMenuItemValidation, let a = item.action, wc.responds(to: a) { return wc.validateMenuItem(item) }
            return true
        }
    }
}
