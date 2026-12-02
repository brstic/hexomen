import AppKit
import HexomenCore

/// Runs long operations off the main thread with progress and cancellation, reporting through the
/// owning window's status bar. Drawing, scrolling and tab switching keep working meanwhile.
enum JobRunner {
    static func run<T>(title: String, owner: DocumentWindowController?,
                       work: @escaping (CancellationToken, @escaping (Int64, Int64) -> Void) throws -> T,
                       completion: @escaping (Result<T, Error>) -> Void) {
        let token = CancellationToken()
        let status = owner?.statusBar
        status?.beginJob(title: title, token: token)
        var lastUpdate = DispatchTime.now()
        let lock = NSLock()
        let progress: (Int64, Int64) -> Void = { done, total in
            lock.lock()
            let now = DispatchTime.now()
            let due = now.uptimeNanoseconds - lastUpdate.uptimeNanoseconds > 50_000_000
            if due { lastUpdate = now }
            lock.unlock()
            guard due else { return }
            DispatchQueue.main.async { status?.updateJob(done: done, total: total) }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work(token, progress) }
            DispatchQueue.main.async {
                status?.endJob()
                completion(result)
            }
        }
    }
}

final class StatusBarView: NSView {
    private let offsetLabel = NSTextField(labelWithString: "")
    private let blockLabel = NSTextField(labelWithString: "")
    private let lengthLabel = NSTextField(labelWithString: "")
    private let modeLabel = NSTextField(labelWithString: "")
    private let flagsLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var token: CancellationToken?
    private var messageTimer: Timer?
    var onModeClick: (() -> Void)?
    var onFlagsClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        for l in [offsetLabel, blockLabel, lengthLabel, modeLabel, flagsLabel, messageLabel] {
            l.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            l.textColor = .secondaryLabelColor
            l.lineBreakMode = .byTruncatingTail
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        offsetLabel.setAccessibilityIdentifier("statusOffset")
        blockLabel.setAccessibilityIdentifier("statusBlock")
        lengthLabel.setAccessibilityIdentifier("statusLength")
        modeLabel.setAccessibilityIdentifier("statusMode")
        flagsLabel.setAccessibilityIdentifier("statusFlags")
        messageLabel.setAccessibilityIdentifier("statusMessage")
        offsetLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        modeLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        flagsLabel.textColor = .systemOrange
        messageLabel.textColor = .labelColor
        progress.style = .bar
        progress.isIndeterminate = false
        progress.controlSize = .small
        progress.minValue = 0; progress.maxValue = 1
        progress.isHidden = true
        progress.widthAnchor.constraint(equalToConstant: 120).isActive = true
        cancelButton.bezelStyle = .inline
        cancelButton.controlSize = .small
        cancelButton.target = self
        cancelButton.action = #selector(cancelJob)
        cancelButton.isHidden = true
        let modeClick = NSClickGestureRecognizer(target: self, action: #selector(modeClicked))
        modeLabel.addGestureRecognizer(modeClick)
        let flagsClick = NSClickGestureRecognizer(target: self, action: #selector(flagsClicked))
        flagsLabel.addGestureRecognizer(flagsClick)

        let stack = NSStackView(views: [offsetLabel, sep(), blockLabel, sep(), lengthLabel, sep(), modeLabel, flagsLabel, messageLabel, NSView(), progress, cancelButton])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    private func sep() -> NSView {
        let b = NSBox(); b.boxType = .separator
        b.widthAnchor.constraint(equalToConstant: 1).isActive = true
        b.heightAnchor.constraint(equalToConstant: 12).isActive = true
        return b
    }

    override func draw(_ dirtyRect: NSRect) {
        // Fill only our own bounds: since macOS 14 views do not clip to bounds by default, and filling the
        // whole dirtyRect painted over the grid and inspector during full-window redraws.
        NSColor.windowBackgroundColor.setFill(); dirtyRect.intersection(bounds).fill()
        NSColor.separatorColor.setFill(); NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    @objc private func modeClicked() { onModeClick?() }
    @objc private func flagsClicked() { onFlagsClick?() }

    func update(editor: EditorController) {
        let s = editor.selection
        let sectorInfo = editor.options.sectorSize > 0 && editor.segments == nil ? "  Sector: \(editor.caret / Int64(editor.options.sectorSize))" : ""
        offsetLabel.stringValue = "Offset(\(editor.options.radix.short)): \(editor.formatOffset(s.caret))\(sectorInfo)"
        if s.isEmpty {
            blockLabel.stringValue = "Block(\(editor.options.radix.short)): —"
            lengthLabel.stringValue = "Length(\(editor.options.radix.short)): 0"
        } else {
            blockLabel.stringValue = "Block(\(editor.options.radix.short)): \(editor.formatOffset(s.range.lowerBound))–\(editor.formatOffset(s.range.upperBound - 1))"
            lengthLabel.stringValue = "Length(\(editor.options.radix.short)): \(editor.options.radix.format(UInt64(s.range.length), digits: 1))"
        }
        modeLabel.stringValue = editor.mode == .insert ? "Insert" : "Overwrite"
        var flags: [String] = []
        if editor.model.isReadOnly { flags.append("Read-only") }
        if editor.model.isFixedSize { flags.append("🔒 Fixed size") }
        if editor.pending != nil { flags.append("Nibble pending (Esc to cancel)") }
        flagsLabel.stringValue = flags.joined(separator: "  ")
        let total = editor.length
        toolTip = "File size: \(total) bytes (\(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)))"
    }

    func showMessage(_ m: String) {
        messageLabel.stringValue = m
        messageLabel.toolTip = m
        NSAccessibility.post(element: messageLabel, notification: .announcementRequested, userInfo: [.announcement: m, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        messageTimer?.invalidate()
        messageTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in self?.messageLabel.stringValue = "" }
    }

    func beginJob(title: String, token: CancellationToken) {
        self.token = token
        progress.doubleValue = 0
        progress.isHidden = false
        cancelButton.isHidden = false
        messageTimer?.invalidate()
        messageLabel.stringValue = title + "…"
    }

    func updateJob(done: Int64, total: Int64) {
        progress.doubleValue = total > 0 ? Double(done) / Double(total) : 0
    }

    func endJob() {
        token = nil
        progress.isHidden = true
        cancelButton.isHidden = true
        messageLabel.stringValue = ""
    }

    @objc private func cancelJob() { token?.cancel() }
}
