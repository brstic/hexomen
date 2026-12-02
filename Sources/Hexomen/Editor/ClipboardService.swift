import AppKit
import HexomenCore

extension NSPasteboard.PasteboardType {
    /// Private raw-bytes type: exact byte values, no text conversion.
    static let hexomenRaw = NSPasteboard.PasteboardType("app.hexomen.raw-bytes")
}

struct ClipboardError: Error { let message: String }

enum ClipboardService {
    enum TextRepresentation { case hex, decoded(SingleByteCodePage), none }

    /// Maximum size of a textual rendering placed next to the raw bytes.
    static let maxTextRepresentationBytes = 4 << 20

    static func write(bytes: [UInt8], textRepresentation: TextRepresentation) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(Data(bytes), forType: .hexomenRaw)
        guard bytes.count <= maxTextRepresentationBytes else { return }
        switch textRepresentation {
        case .hex: pb.setString(CopyFormats.hexString(bytes: bytes), forType: .string)
        case let .decoded(cp): pb.setString(String(bytes.map { cp.decode($0) ?? "." }), forType: .string)
        case .none: break
        }
    }

    static func writeText(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }

    /// Reads bytes to paste. Raw Hexomen bytes win; otherwise text is parsed as hex (hex pane) or
    /// encoded with the code page (text pane).
    static func read(forHexPane: Bool, codePage: SingleByteCodePage) -> Result<[UInt8], ClipboardError> {
        let pb = NSPasteboard.general
        if let d = pb.data(forType: .hexomenRaw) { return .success([UInt8](d)) }
        guard let s = pb.string(forType: .string) else { return .failure(ClipboardError(message: "The clipboard contains no data that can be pasted.")) }
        if forHexPane {
            switch NumberParser.parseHexBytes(s) {
            case let .success(b): return .success(b)
            case let .failure(e): return .failure(ClipboardError(message: "The clipboard text is not valid hex: \(e.description) Paste into the text pane to insert it as characters."))
            }
        }
        var out: [UInt8] = []
        out.reserveCapacity(s.count)
        for ch in s {
            guard let b = codePage.encode(ch) else {
                return .failure(ClipboardError(message: "“\(ch)” cannot be represented in \(codePage.displayName); nothing was pasted."))
            }
            out.append(b)
        }
        return .success(out)
    }
}
