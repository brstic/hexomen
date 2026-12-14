import AppKit
import HexomenCore

/// Lets the user pick checksum/hash algorithms (plus a custom CRC) and the scope.
enum ChecksumSheet {
    static let defaultsKey = "checksumSelection"

    static func run(on window: NSWindow?, hasSelection: Bool, completion: @escaping ([ChecksumAlgorithm], Bool) -> Void) {
        let algorithms = ChecksumAlgorithm.standardList
        let saved = Set(UserDefaults.standard.stringArray(forKey: defaultsKey) ?? ["CRC-32/ISO-HDLC", "MD5", "SHA-1", "SHA-256"])
        let f = FormSheet(title: "Checksums & Hashes", okTitle: "Compute", width: 520)
        let list = NSStackView()
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 2
        var boxes: [NSButton] = []
        for a in algorithms {
            let b = NSButton(checkboxWithTitle: a.displayName, target: nil, action: nil)
            b.state = saved.contains(where: { a.displayName.hasPrefix($0) }) ? .on : .off
            b.controlSize = .small
            if case let .crc(p) = a {
                b.toolTip = String(format: "width %d, poly 0x%llX, init 0x%llX, refin %@, refout %@, xorout 0x%llX", p.width, p.poly, p.initial, p.reflectIn ? "true" : "false", p.reflectOut ? "true" : "false", p.xorOut)
            }
            boxes.append(b); list.addArrangedSubview(b)
        }
        let scroll = NSScrollView()
        let docView = FlippedView()
        docView.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([list.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 4), list.topAnchor.constraint(equalTo: docView.topAnchor, constant: 4),
                                     list.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -4), list.trailingAnchor.constraint(equalTo: docView.trailingAnchor)])
        docView.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = docView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        docView.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 330).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 220).isActive = true
        f.custom("Algorithms:", scroll)
        f.check("custom", title: "Custom CRC")
        f.text("width", label: "Width (bits):", value: "32", width: 120)
        f.text("poly", label: "Polynomial (hex):", value: "04C11DB7", width: 120)
        f.text("init", label: "Init (hex):", value: "FFFFFFFF", width: 120)
        f.check("refin", title: "Reflect input", on: true)
        f.check("refout", title: "Reflect output", on: true)
        f.text("xorout", label: "XOR out (hex):", value: "FFFFFFFF", width: 120)
        f.popup("scope", label: "Scope:", items: ["Entire document", "Selection"], selected: hasSelection ? 1 : 0)
        if !hasSelection { (f.fields["scope"] as? NSPopUpButton)?.item(at: 1)?.isEnabled = false; (f.fields["scope"] as? NSPopUpButton)?.autoenablesItems = false }
        f.note("Additive checksums sum bytes into the accumulator width without negation. Results include unsaved changes.")
        var chosen: [ChecksumAlgorithm] = []
        f.run(on: window, validate: {
            chosen = zip(algorithms, boxes).filter { $0.1.state == .on }.map(\.0)
            if f.bool("custom") {
                guard let w = Int(f.string("width")), (1...64).contains(w) else { return "CRC width must be 1–64." }
                let mask: UInt64 = w == 64 ? .max : (1 << UInt64(w)) - 1
                guard let poly = NumberParser.parseUnsigned(f.string("poly")), poly <= mask, poly & 1 == 1 || poly != 0 else { return "Enter a valid polynomial that fits the width." }
                guard let ini = NumberParser.parseUnsigned(f.string("init")), ini <= mask else { return "Init must fit the width." }
                guard let xo = NumberParser.parseUnsigned(f.string("xorout")), xo <= mask else { return "XOR out must fit the width." }
                chosen.append(.crc(CRCParameters(name: "Custom CRC-\(w) (poly \(String(poly, radix: 16, uppercase: true)))", width: w, poly: poly, initial: ini,
                                                 reflectIn: f.bool("refin"), reflectOut: f.bool("refout"), xorOut: xo)))
            }
            return chosen.isEmpty ? "Select at least one algorithm." : nil
        }, commit: {
            UserDefaults.standard.set(zip(algorithms, boxes).filter { $0.1.state == .on }.map(\.0.displayName), forKey: defaultsKey)
            completion(chosen, f.index("scope") == 1)
        })
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Chooses the two documents to compare (open documents or files on disk).
enum CompareSheet {
    static func run(on window: NSWindow?, current: HexDocument, completion: @escaping (HexDocument, HexDocument, CompareMode) -> Void) {
        let docs = NSDocumentController.shared.documents.compactMap { $0 as? HexDocument }
        let names = docs.map { $0.displayName ?? "Untitled" }
        let f = FormSheet(title: "Compare", okTitle: "Compare")
        f.popup("left", label: "Left:", items: names + ["Choose File…"], selected: docs.firstIndex(of: current) ?? 0)
        f.popup("right", label: "Right:", items: names + ["Choose File…"], selected: docs.count > 1 ? (docs.firstIndex(of: current) == 0 ? 1 : 0) : names.count)
        f.popup("mode", label: "Mode:", items: [CompareMode.smart.title, CompareMode.positional.title],
                selected: UserDefaults.standard.integer(forKey: "compareMode"))
        f.note("Smart compare re-aligns after inserted or deleted bytes, so one insertion is one difference. Positional compares byte n with byte n. Unsaved edits are included.")
        f.run(on: window, validate: {
            if f.index("left") == f.index("right") && f.index("left") < docs.count { return "Choose two different documents." }
            return nil
        }, commit: {
            func resolve(_ i: Int, _ done: @escaping (HexDocument?) -> Void) {
                if i < docs.count { done(docs[i]); return }
                let p = NSOpenPanel()
                p.message = "Choose a file to compare"
                guard p.runModal() == .OK, let url = p.url else { done(nil); return }
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, err in
                    if let err { NSApp.presentError(err) }
                    done(d as? HexDocument)
                }
            }
            resolve(f.index("left")) { l in
                guard let l else { return }
                resolve(f.index("right")) { r in
                    guard let r else { return }
                    let m = CompareMode(rawValue: f.index("mode")) ?? .smart
                    UserDefaults.standard.set(m.rawValue, forKey: "compareMode")
                    completion(l, r, m)
                }
            }
        })
    }
}
