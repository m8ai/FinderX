import AppKit

/// Fortschritt eines Hintergrund-Vorgangs. Wird vom Arbeits-Thread geschrieben und vom Main-Thread gelesen.
final class JobProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _totalBytes: Int64 = 0
    private var _doneBytes: Int64 = 0
    private var _currentBytes: Int64 = 0
    private var _totalItems = 0
    private var _doneItems = 0
    private var _currentName = ""
    private var _cancelled = false

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    var isCancelled: Bool { locked { _cancelled } }
    func cancel() { locked { _cancelled = true } }

    func setTotals(bytes: Int64, items: Int) { locked { _totalBytes = bytes; _totalItems = items } }
    func beginItem(_ name: String) { locked { _currentName = name; _currentBytes = 0 } }
    func finishItem() { locked { _doneItems += 1 } }
    func addDone(bytes: Int64) { locked { _doneBytes += bytes; _currentBytes = 0 } }
    func setCurrent(bytes: Int64) { locked { _currentBytes = bytes } }

    var snapshot: (total: Int64, done: Int64, items: Int, doneItems: Int, name: String) {
        locked { (_totalBytes, _doneBytes + _currentBytes, _totalItems, _doneItems, _currentName) }
    }
}

/// Kleines Fortschrittsfenster wie unter Windows ("45 % abgeschlossen", Abbrechen).
/// Erscheint erst, wenn ein Vorgang länger als ~0,4 s dauert.
final class ProgressPanel {
    let panel: NSPanel
    private let titleLabel = NSTextField(labelWithString: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private weak var parent: NSWindow?
    private let progress: JobProgress
    private var timer: Timer?
    private let start = Date()
    private var finished = false
    private var closeObserver: NSObjectProtocol?
    private let showsBytes: Bool

    /// Vorgänge, die gerade laufen oder warten. Nur auf dem Main-Thread benutzt.
    private(set) static var running: [ProgressPanel] = []
    var title: String { titleLabel.stringValue }

    init(title: String, progress: JobProgress, parent: NSWindow?, showsBytes: Bool = true) {
        self.progress = progress
        self.parent = parent
        self.showsBytes = showsBytes
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 140),
                        styleMask: [.titled], backing: .buffered, defer: true)
        panel.title = "FinderX"
        panel.isReleasedWhenClosed = false

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        for l in [nameLabel, detailLabel] {
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            l.lineBreakMode = .byTruncatingMiddle
        }
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 1
        bar.isIndeterminate = true
        bar.startAnimation(nil)

        let cancel = NSButton(title: "Abbrechen", target: nil, action: nil)
        cancel.bezelStyle = .push
        cancel.keyEquivalent = "\u{1b}"

        let stack = NSStackView(views: [titleLabel, bar, nameLabel, detailLabel, cancel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.setCustomSpacing(10, after: detailLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = stack
        bar.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        cancel.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -16).isActive = true
        titleLabel.widthAnchor.constraint(equalTo: bar.widthAnchor).isActive = true
        nameLabel.widthAnchor.constraint(equalTo: bar.widthAnchor).isActive = true

        cancel.target = self
        cancel.action = #selector(cancelPressed)
    }

    func start(after delay: TimeInterval = 0.4) {
        Self.running.append(self)
        if let parent {
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent,
                                                                   queue: nil) { [weak self] _ in self?.detach() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            guard !finished else { return }
            if let parent {
                let f = parent.frame
                panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.midY - panel.frame.height / 2))
                parent.addChildWindow(panel, ordered: .above)
            } else {
                panel.center()
            }
            panel.orderFront(nil)
            refresh()
            let t = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in self?.refresh() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    /// Das Fenster dazu wird geschlossen: Der Fortschritt bleibt allein sichtbar.
    private func detach() {
        let shown = panel.isVisible
        parent?.removeChildWindow(panel)
        parent = nil
        if shown { DispatchQueue.main.async { [self] in if !finished { panel.orderFront(nil) } } }
    }

    /// Ganz zum Schluss, nach Fehlermeldungen und Eintrag in den Rückgängig-Verlauf: Der Vorgang ist erledigt.
    func done() {
        Self.running.removeAll { $0 === self }
        QuitGuard.jobEnded()
    }

    /// Blendet das Fortschrittsfenster aus.
    func finish() {
        finished = true
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        timer?.invalidate()
        timer = nil
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    @objc func cancelPressed() {
        progress.cancel()
        detailLabel.stringValue = "Wird abgebrochen …"
    }

    private func refresh() {
        let s = progress.snapshot
        nameLabel.stringValue = s.name
        if progress.isCancelled { return }
        if showsBytes, s.total > 0 {
            let fraction = min(1, Double(s.done) / Double(s.total))
            bar.isIndeterminate = false
            bar.doubleValue = fraction
            var text = "\(Int(fraction * 100)) % · \(Format.size(s.done)) von \(Format.size(s.total))"
            let elapsed = Date().timeIntervalSince(start)
            if fraction > 0.02, elapsed > 1 {
                let remaining = elapsed / fraction - elapsed
                text += " · noch ca. " + Self.duration(remaining)
            }
            detailLabel.stringValue = text
        } else if s.items > 0 {
            bar.isIndeterminate = false
            bar.doubleValue = Double(s.doneItems) / Double(s.items)
            detailLabel.stringValue = "\(s.doneItems) von \(s.items) Elementen"
        } else {
            detailLabel.stringValue = "Bitte warten …"
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(max(1, Int(seconds))) s" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min" }
        return String(format: "%.1f h", seconds / 3600)
    }
}
