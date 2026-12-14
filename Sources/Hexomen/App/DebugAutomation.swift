import AppKit
import HexomenCore

/// Launch-argument hooks used by acceptance scripts and UI tests (no effect in normal use):
///   -openFile <path>             open a document
///   -appearance light|dark       force an appearance
///   -windowSize <w>x<h>          resize the document window (points)
///   -showResults                 open the results panel
///   -script "<cmd>;<cmd>"        run editor commands: goto:<hex>, select:<hex>-<hexInclusive>, type:<hexdigits>,
///                                pasteInsert:<hex>, pasteWrite:<hex>, findall:<hex>, checksums, stats, insertMode, undo
///   -captureWindow <path.png>    render the key window to a PNG after a delay
///   -dumpState <path.txt>        write caret/selection/status text after the script
///   -quitAfterCapture            terminate after capture
enum DebugAutomation {
    static func value(_ name: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }
    static func flag(_ name: String) -> Bool { ProcessInfo.processInfo.arguments.contains(name) }

    static func applyEarly() {
        if let ap = value("-appearance") { NSApp.appearance = NSAppearance(named: ap == "dark" ? .darkAqua : .aqua) }
    }

    static func runAfterLaunch() {
        guard value("-captureWindow") != nil || value("-script") != nil || value("-windowSize") != nil || value("-dumpState") != nil || flag("-showResults") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard let wc = NSApp.windows.compactMap({ $0.windowController as? DocumentWindowController }).first else {
                let diag = "no document window; windows=\(NSApp.windows.map { "\(type(of: $0)) \($0.title) visible=\($0.isVisible)" }) docs=\(NSDocumentController.shared.documents)"
                if let path = value("-dumpState") { try? diag.write(toFile: path, atomically: true, encoding: .utf8) }
                NSLog("%@", diag)
                if flag("-quitAfterCapture") { NSApp.terminate(nil) }
                return
            }
            if let s = value("-windowSize") {
                let p = s.split(separator: "x").compactMap { Double($0) }
                if p.count == 2 { wc.window?.setContentSize(NSSize(width: p[0], height: p[1])); wc.window?.center() }
            }
            if flag("-showResults") { wc.setResultsVisible(true) }
            let steps = (value("-script") ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            runSequential(steps[...], wc) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if let path = value("-dumpState") { try? dumpState(wc).write(toFile: path, atomically: true, encoding: .utf8) }
                if let path = value("-captureWindow"), let w = wc.window { capture(w, to: path) }
                if flag("-quitAfterCapture") {
                    for case let d as HexDocument in NSDocumentController.shared.documents { d.model.markSaved(); d.updateChangeCount(.changeCleared) }
                    NSApp.terminate(nil)
                }
            }
            }
        }
    }

    /// Runs one step per run-loop turn so sheets, menus and redraws behave like real interaction.
    static func runSequential(_ steps: ArraySlice<String>, _ wc: DocumentWindowController, done: @escaping () -> Void) {
        guard let first = steps.first else { done(); return }
        if first.hasPrefix("wait:") {
            DispatchQueue.main.asyncAfter(deadline: .now() + (Double(first.dropFirst(5)) ?? 0.5)) { runSequential(steps.dropFirst(), wc, done: done) }
            return
        }
        if !runEventStep(first, wc) { run(first, wc) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { runSequential(steps.dropFirst(), wc, done: done) }
    }

    static let keyCodes: [String: UInt16] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37,
        "j": 38, "k": 40, "n": 45, "m": 46, "left": 123, "right": 124, "down": 125, "up": 126, "tab": 48, "return": 36, "escape": 53, "delete": 51,
        "fwddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "space": 49]
    static let functionChars: [String: Int] = ["left": NSLeftArrowFunctionKey, "right": NSRightArrowFunctionKey, "down": NSDownArrowFunctionKey, "up": NSUpArrowFunctionKey,
        "home": NSHomeFunctionKey, "end": NSEndFunctionKey, "pageup": NSPageUpFunctionKey, "pagedown": NSPageDownFunctionKey, "fwddelete": NSDeleteFunctionKey]

    /// Synthesizes a key press, e.g. "cmd+l", "shift+right", "tab", "opt+left", "A".
    static func sendKey(_ spec: String, to window: NSWindow) {
        var mods: NSEvent.ModifierFlags = []
        var parts = spec.split(separator: "+").map(String.init)
        let key = parts.removeLast()
        for m in parts {
            switch m { case "cmd": mods.insert(.command); case "shift": mods.insert(.shift); case "opt": mods.insert(.option); case "ctrl": mods.insert(.control); default: break }
        }
        let lower = key.lowercased()
        let code = keyCodes[lower] ?? 0
        var chars: String
        if let f = functionChars[lower] { chars = String(UnicodeScalar(UInt32(f))!); mods.insert(.function); if f < 0xF72C { mods.insert(.numericPad) } }
        else if lower == "tab" { chars = mods.contains(.shift) ? "\u{19}" : "\t" }
        else if lower == "return" { chars = "\r" } else if lower == "escape" { chars = "\u{1b}" } else if lower == "delete" { chars = "\u{7f}" }
        else if lower == "space" { chars = " " } else { chars = key.count == 1 ? key : lower }
        let ignoring = chars.lowercased()
        let shown = mods.contains(.shift) && chars.count == 1 && chars.first!.isLetter ? chars.uppercased() : chars
        guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, characters: shown, charactersIgnoringModifiers: ignoring,
                                          isARepeat: false, keyCode: code) else { return }
        if mods.contains(.command), let item = findMenuItem(NSApp.mainMenu, key: ignoring, mods: mods.intersection([.command, .shift, .option, .control])) {
            dispatch(item, window: window)
            return
        }
        let target = window.attachedSheet ?? window
        target.sendEvent(down)
        if let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: shown, charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: code) {
            target.sendEvent(up)
        }
    }

    static func sendMouse(_ type: NSEvent.EventType, at p: NSPoint, in window: NSWindow, mods: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) {
            window.sendEvent(e)
        }
    }

    /// Event-level steps. Returns false when the step is not an event step.
    static func runEventStep(_ step: String, _ wc: DocumentWindowController) -> Bool {
        guard let window = wc.window else { return false }
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "key": sendKey(arg, to: window)
        case "keys": for ch in arg { sendKey(String(ch), to: window) }
        case "click", "shiftclick":
            // click:<hexOffset>[,text|hex][,low]
            let a = arg.split(separator: ",").map(String.init)
            guard let off = NumberParser.parseOffset(a[0]), let p = wc.hexView.point(forOffset: off, pane: a.count > 1 && a[1] == "text" ? .text : .hex, lowNibble: a.contains("low")) else { return true }
            let wp = wc.hexView.convert(p, to: nil)
            let mods: NSEvent.ModifierFlags = parts[0] == "shiftclick" ? [.shift] : []
            sendMouse(.leftMouseDown, at: wp, in: window, mods: mods); sendMouse(.leftMouseUp, at: wp, in: window, mods: mods)
        case "dragDivider":
            // dragDivider:<dx> drags the grid/inspector divider horizontally by dx points with real mouse events.
            guard let split = wc.inspector.superview as? NSSplitView, let dx = Double(arg) else { return true }
            let divX = wc.inspector.frame.minX - split.dividerThickness / 2
            let p0 = split.convert(NSPoint(x: divX, y: split.bounds.midY), to: nil)
            let p1 = NSPoint(x: p0.x + CGFloat(dx), y: p0.y)
            sendMouse(.leftMouseDown, at: p0, in: window)
            sendMouse(.leftMouseDragged, at: NSPoint(x: (p0.x + p1.x) / 2, y: p0.y), in: window)
            sendMouse(.leftMouseDragged, at: p1, in: window)
            sendMouse(.leftMouseUp, at: p1, in: window)
        case "drag":
            // drag:<fromHex>-<toHex>
            let a = arg.split(separator: "-").compactMap { NumberParser.parseOffset(String($0)) }
            guard a.count == 2, let p0 = wc.hexView.point(forOffset: a[0], pane: .hex), let p1 = wc.hexView.point(forOffset: a[1], pane: .hex) else { return true }
            sendMouse(.leftMouseDown, at: wc.hexView.convert(p0, to: nil), in: window)
            sendMouse(.leftMouseDragged, at: wc.hexView.convert(NSPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2), to: nil), in: window)
            sendMouse(.leftMouseDragged, at: wc.hexView.convert(p1, to: nil), in: window)
            sendMouse(.leftMouseUp, at: wc.hexView.convert(p1, to: nil), in: window)
        case "field":
            // field:<accessibilityIdentifier>=<text>   (in the attached sheet)
            let kv = arg.split(separator: "=", maxSplits: 1).map(String.init)
            if let root = window.attachedSheet?.contentView, let f = findView(root, id: kv[0]) as? NSTextField {
                f.stringValue = kv.count > 1 ? kv[1] : ""
                NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: f)
                // Designed sheets observe the field directly; FormSheet fields too.
            }
        case "popup":
            let kv = arg.split(separator: "=", maxSplits: 1).map(String.init)
            if let root = window.attachedSheet?.contentView, let i = Int(kv[1]) {
                if let p = findView(root, id: kv[0]) as? NSPopUpButton { p.selectItem(at: i); _ = p.target?.perform(p.action, with: p) }
                else if let c = findView(root, id: kv[0]) as? NSSegmentedControl { c.selectedSegment = i; _ = c.target?.perform(c.action, with: c) }
            }
        case "tab":
            if let root = window.attachedSheet?.contentView, let t = findView(root, id: "findTabs") as? NSTabView, let i = Int(arg) { t.selectTabViewItem(at: i) }
        case "button":
            if let root = window.attachedSheet?.contentView, let b = findView(root, id: arg) as? NSButton { b.performClick(nil) }
        case "menu":
            // menu:<Top>/<Item>
            let path = arg.split(separator: "/").map(String.init)
            if let top = NSApp.mainMenu?.item(withTitle: path[0])?.submenu, let item = top.item(withTitle: path[1]) { dispatch(item, window: window) }
        default: return false
        }
        return true
    }

    /// Finds the menu item with a key equivalent, like NSMenu does for a key event.
    static func findMenuItem(_ menu: NSMenu?, key: String, mods: NSEvent.ModifierFlags) -> NSMenuItem? {
        guard let menu else { return nil }
        for item in menu.items {
            if let sub = item.submenu, let f = findMenuItem(sub, key: key, mods: mods) { return f }
            if item.keyEquivalent.lowercased() == key && item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == mods { return item }
        }
        return nil
    }

    /// Sends a menu item's action through the window's responder chain, then the window controller,
    /// document and app delegate (what AppKit does for the key window), honouring validation.
    static func dispatch(_ item: NSMenuItem, window: NSWindow) {
        guard let action = item.action else { return }
        var candidates: [AnyObject] = []
        if let t = item.target { candidates.append(t) }
        var r: NSResponder? = window.attachedSheet?.firstResponder ?? window.firstResponder
        while let x = r { candidates.append(x); r = x.nextResponder }
        candidates.append(window)
        if let wc = window.windowController { candidates.append(wc); if let d = wc.document { candidates.append(d as AnyObject) } }
        candidates.append(NSDocumentController.shared)
        if let d = NSApp.delegate { candidates.append(d) }
        for c in candidates where c.responds(to: action) {
            if let v = c as? NSMenuItemValidation, !v.validateMenuItem(item) { NSLog("automation: %@ disabled", item.title); return }
            NSApp.sendAction(action, to: c, from: item)
            return
        }
        NSLog("automation: no target for %@", item.title)
    }

    static func findView(_ v: NSView, id: String) -> NSView? {
        if v.accessibilityIdentifier() == id { return v }
        for s in v.subviews { if let f = findView(s, id: id) { return f } }
        return nil
    }

    static func run(_ script: String, _ wc: DocumentWindowController) {
        let e = wc.editor
        for cmd in script.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            let parts = cmd.split(separator: ":", maxSplits: 1).map(String.init)
            let arg = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "goto": e.moveCaret(to: NumberParser.parseOffset(arg) ?? 0, extend: false); wc.hexView.ensureCaretVisible()
            case "select":
                let r = arg.split(separator: "-").compactMap { NumberParser.parseOffset(String($0)) }
                if r.count == 2 { e.select(range: r[0]..<(r[1] + 1)) }
            case "type": for ch in arg { if let d = ch.hexDigitValue { e.typeHexDigit(UInt8(d)) } }
            case "text": e.pane = .text; e.typeText(arg)
            case "pane": e.pane = arg == "text" ? .text : .hex
            case "pasteInsert": if case let .success(b) = NumberParser.parseHexBytes(arg) { ClipboardService.write(bytes: b, textRepresentation: .hex); e.pasteInsert() }
            case "pasteWrite": if case let .success(b) = NumberParser.parseHexBytes(arg) { ClipboardService.write(bytes: b, textRepresentation: .hex); e.pasteWrite() }
            case "insertMode": e.mode = .insert
            case "lock": e.model.isFixedSize = true; e.mode = .overwrite
            case "undo": wc.document?.undoManager?.undo()
            case "bookmark": e.setBookmark(Int(arg) ?? 0)
            case "findall":
                if case let .success(n) = NeedleBuilder.hex(arg) { wc.execute(SearchRequest(needle: n, replacement: nil, direction: .all, scope: .entireDocument), action: .findAll) }
            case "findtext":
                if case let .success(n) = NeedleBuilder.text(arg, encoding: .codePage(e.options.codePage), matchCase: false) { wc.execute(SearchRequest(needle: n, replacement: nil, direction: .all, scope: .entireDocument), action: .findAll) }
            case "checksums":
                let algs: [ChecksumAlgorithm] = [.crc(.crc32ISOHDLC), .crc(.crc32ISCSI), .crc(.crc16IBM3740), .md5, .sha256]
                let snap = e.model.snapshot()
                if let r = try? ChecksumAlgorithm.compute(algs, reader: snap.table, range: 0..<snap.table.count) {
                    wc.results.checksums.rows = r.map { ResultRow(columns: [$0.algorithm.displayName, $0.hex, "Entire document, \(snap.table.count) bytes"], range: nil, revision: snap.revision, document: wc.doc, copyText: $0.hex) }
                    wc.setResultsVisible(true); wc.results.show("checksums")
                }
            case "stats": wc.showStatistics(nil)
            case "bpr": wc.editor.options.bytesPerRow = Int(arg) ?? 16
            case "redo": wc.document?.undoManager?.redo()
            case "drop":
                // Simulated Finder drag onto the window content (FileDropView), with a real pasteboard.
                let pb = NSPasteboard(name: NSPasteboard.Name("hexomen.test.drag.\(UUID().uuidString)"))
                pb.clearContents(); pb.writeObjects([URL(fileURLWithPath: arg) as NSURL])
                if let dv = wc.window?.contentView as? FileDropView {
                    let info = TestDraggingInfo(pasteboard: pb, window: wc.window)
                    if dv.draggingEntered(info) != [], dv.prepareForDragOperation(info) { _ = dv.performDragOperation(info) }
                }
            case "cacheShot":
                // Standard AppKit rendering path (cacheDisplay) of selected views, for diagnosing on-screen drawing.
                func shot(_ v: NSView?, _ name: String) {
                    guard let v, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arg + "-" + name + ".png"))
                }
                shot(wc.hexView, "hex"); shot(wc.inspector, "inspector"); shot(wc.window?.contentView, "content"); shot(wc.statusBar, "status")
                shot(wc.hexView.superview, "leftSplit"); shot(wc.hexView.superview?.superview, "mainSplit")
            case "saveTo":
                // Save a copy (NSDocument save-to operation): the open document keeps its URL.
                let url = URL(fileURLWithPath: arg)
                wc.document?.save(to: url, ofType: "public.data", for: .saveToOperation) { err in if let err { NSLog("saveTo failed: %@", "\(err)") } }
            case "saveAs":
                let url = URL(fileURLWithPath: arg)
                wc.document?.save(to: url, ofType: "public.data", for: .saveAsOperation) { err in if let err { NSLog("saveAs failed: %@", "\(err)") } }
            case "save": (wc.document as? NSDocument)?.save(nil as Any?)
            case "compareWith", "compareWithPositional":
                let url = URL(fileURLWithPath: arg)
                let mode: CompareMode = parts[0] == "compareWith" ? .smart : .positional
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, _ in
                    if let other = d as? HexDocument { wc.runCompare(left: wc.doc, right: other, mode: mode) }
                }
            case "compareNext": CompareWindowController.current?.nextDifference(nil)
            case "comparePrevious": CompareWindowController.current?.previousDifference(nil)
            case "sheetShot":
                if let sh = wc.window?.attachedSheet { capture(sh, to: arg) }
            case "sheetShotCache":
                // AppKit's own rendering path (includes layer-backed controls such as segmented controls).
                if let v = wc.window?.attachedSheet?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arg))
                }
            case "compareShot":
                if let w = CompareWindowController.current?.window { capture(w, to: arg) }
            case "printPDF":
                let info = wc.doc.printInfo.copy() as! NSPrintInfo
                info.jobDisposition = .save
                info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = URL(fileURLWithPath: arg)
                let range = e.selection.isEmpty ? 0..<e.length : e.selection.range
                let view = HexPrintView(document: wc.doc, range: range, printInfo: info)
                let op = NSPrintOperation(view: view, printInfo: info)
                op.showsPrintPanel = false; op.showsProgressPanel = false
                op.run()
                NSLog("printed pages=%d", view.pageCount)
            case "delete": e.deleteForward()
            case "backspace": e.deleteBackward()
            case "fill": if case let .success(b) = NumberParser.parseHexBytes(arg) { e.perform { try e.model.fill(e.selection.range, pattern: b, selection: e.selection) } }
            default: break
            }
        }
        wc.hexView.needsDisplay = true
    }

    static func dumpState(_ wc: DocumentWindowController) -> String {
        let e = wc.editor
        var s = "length=\(e.length)\ncaret=\(e.caret)\nselection=\(e.selection.range.lowerBound)..<\(e.selection.range.upperBound)\n"
        s += "fileURL=\(wc.document?.fileURL?.path ?? "nil")\n"
        s += "mode=\(e.mode == .insert ? "insert" : "overwrite")\nfixed=\(e.model.isFixedSize)\nreadOnly=\(e.model.isReadOnly)\ndirty=\(wc.document?.isDocumentEdited ?? false)\n"
        let n = min(e.length, 64)
        s += "bytes=" + ((try? e.model.table.bytes(0..<n)).map { CopyFormats.hexString(bytes: $0) } ?? "") + "\n"
        s += "accessibility=\(wc.hexView.accessibilityAnnouncement())\n"
        s += "searchResults=\(wc.results.search.rows.count)\n"
        s += "visible=\(wc.window?.isVisible ?? false) onActiveSpace=\(wc.window?.isOnActiveSpace ?? false) occlusion=\(wc.window?.occlusionState.rawValue ?? 0) level=\(wc.window?.level.rawValue ?? 0) screen=\(wc.window?.screen?.localizedName ?? "nil")\n"
        s += "inspectorWidth=\(Int(wc.inspector.frame.width)) font=\(wc.hexView.debugFontName)\n"
        s += "frames: hex=\(wc.hexView.frame) inspector=\(wc.inspector.frame) hidden=\(wc.inspector.isHidden) results=\(wc.results.frame) hidden=\(wc.results.isHidden) window=\(wc.window?.frame ?? .zero)\n"
        for r in wc.results.checksums.rows { s += "checksum=\(r.columns[0])=\(r.columns[1])\n" }
        s += "compareRows=\(wc.compareDiffs.count)\n"
        for d in wc.compareDiffs.prefix(20) { s += "diff=\(d.leftOffset),\(d.leftLength),\(d.rightOffset),\(d.rightLength),\(d.kind.rawValue)\n" }
        if let c = CompareWindowController.current {
            s += "compareWindowDiffs=\(c.diffs.count) compareIndex=\(c.currentIndex.map { "\($0 + 1)" } ?? "none") compareMode=\(c.mode.shortTitle)\n"
            s += "compareGridHeight=\(Int(c.leftView.frame.height)) compareListHeight=\(Int(c.listHeight))\n"
            s += "compareLeftTop=\(c.leftView.topRow) compareRightTop=\(c.rightView.topRow)\n"
        }
        s += "statsSummary=\(wc.results.stats.summary.stringValue)\n"
        s += "documents=\(NSDocumentController.shared.documents.compactMap { $0.fileURL?.lastPathComponent }.sorted().joined(separator: ","))\n"
        s += "segments=\(wc.doc.addressedSegments?.map { "\(String($0.address, radix: 16)):\($0.length)" }.joined(separator: ",") ?? "none")\n"
        s += "rowCount=\(e.layout.rowCount)\n"
        s += "caretByte=\(e.model.byte(at: e.caret).map { String(format: "%02X", $0) } ?? "EOF")\n"
        s += "inspector=\(wc.inspector.debugRows())\n"
        return s
    }

    static func capture(_ w: NSWindow, to path: String) {
        guard let view = w.contentView?.superview ?? w.contentView else { return }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let rect = view.bounds
        let scale = w.backingScaleFactor
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * scale), pixelsHigh: Int(rect.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = rect.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        w.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill(); rect.fill()
            drawRecursively(view, in: view)
        }
        NSGraphicsContext.restoreGraphicsState()
        if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: URL(fileURLWithPath: path)) }
    }

    /// Draws a view hierarchy with each view's own `draw(_:)` (works for layer-backed views too).
    private static func drawRecursively(_ v: NSView, in root: NSView) {
        guard !v.isHidden, v.frame.width > 0, v.frame.height > 0, let outer = NSGraphicsContext.current else { return }
        let r = v.convert(v.bounds, to: nil) // window coordinates (unflipped, origin bottom-left)
        let cg = outer.cgContext
        cg.saveGState()
        cg.translateBy(x: r.minX, y: r.minY)
        if v.isFlipped { cg.translateBy(x: 0, y: r.height); cg.scaleBy(x: 1, y: -1) }
        cg.clip(to: CGRect(origin: .zero, size: v.bounds.size))
        cg.translateBy(x: -v.bounds.minX, y: -v.bounds.minY)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: v.isFlipped)
        v.draw(v.bounds)
        NSGraphicsContext.current = outer
        cg.restoreGState()
        for s in v.subviews { drawRecursively(s, in: root) }
    }
}


/// Minimal NSDraggingInfo for simulated drops in automation.
final class TestDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    init(pasteboard: NSPasteboard, window: NSWindow?) { draggingPasteboard = pasteboard; draggingDestinationWindow = window }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { NSPoint(x: 100, y: 100) }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
