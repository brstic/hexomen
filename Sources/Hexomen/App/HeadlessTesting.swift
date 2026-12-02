import AppKit

/// `-uiTestHeadless`: automated UI tests run without taking over the user's screen. Document windows are
/// placed off every display and ignore the mouse, the app is never activated, and menu commands route to
/// the document window even though the app is not frontmost (there is no key window then).
enum HeadlessTesting {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-uiTestHeadless")
    /// Far outside any display arrangement.
    static let offscreenOrigin = NSPoint(x: -30000, y: -30000)
}

final class HexomenApplication: NSApplication {
    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        if HeadlessTesting.isOn, target == nil, keyWindow == nil, let t = self.target(forAction: action, to: nil, from: sender) {
            return super.sendAction(action, to: t, from: sender)
        }
        return super.sendAction(action, to: target, from: sender)
    }

    override func target(forAction action: Selector, to target: Any?, from sender: Any?) -> Any? {
        if let t = super.target(forAction: action, to: target, from: sender) { return t }
        guard HeadlessTesting.isOn, target == nil else { return nil }
        // No key/main window while inactive: walk the document window's responder chain instead.
        guard let w = windows.first(where: { $0.windowController is DocumentWindowController }) else { return delegate }
        var r: NSResponder? = w.attachedSheet?.firstResponder ?? w.firstResponder
        while let x = r { if x.responds(to: action) { return x }; r = x.nextResponder }
        if w.responds(to: action) { return w }
        if let wc = w.windowController {
            if wc.responds(to: action) { return wc }
            if let d = wc.document as? NSObject, d.responds(to: action) { return d }
        }
        if NSDocumentController.shared.responds(to: action) { return NSDocumentController.shared }
        if let d = delegate as? NSObject, d.responds(to: action) { return d }
        return nil
    }
}

/// Document window that, in headless test mode, stays where it is put (off-screen).
final class DocumentWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        HeadlessTesting.isOn ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
    override func setFrameOrigin(_ point: NSPoint) {
        super.setFrameOrigin(HeadlessTesting.isOn ? HeadlessTesting.offscreenOrigin : point)
    }
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var r = frameRect
        if HeadlessTesting.isOn { r.origin = HeadlessTesting.offscreenOrigin }
        super.setFrame(r, display: flag)
    }
}
