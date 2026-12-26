import AppKit

/// Adressleiste wie im Explorer: Pfadsegmente (anklickbar, mit Unterordner-Menü am Pfeil);
/// Klick in die freie Fläche, ⌘L, Alt+D oder F4 schaltet in die Texteingabe.
final class AddressBar: NSView, NSTextFieldDelegate {
    var onNavigate: ((URL) -> Void)?
    var onOpenFile: ((URL) -> Void)?

    private(set) var url: URL = URL(fileURLWithPath: "/")
    private let iconView = NSImageView()
    private let crumbs = NSStackView()
    private let field = NSTextField()
    private var segments: [(button: NSButton, chevron: NSButton)] = []
    private let overflow = NSButton()
    private var isEditing = false
    private var editCancelled = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Ab macOS 26 ist das Suchfeld daneben ganz abgerundet.
        if #available(macOS 26, *) { layer?.cornerRadius = 14 } else { layer?.cornerRadius = 5 }
        layer?.borderWidth = 1

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        overflow.bezelStyle = .inline
        overflow.isBordered = false
        overflow.title = "«"
        overflow.target = self
        overflow.action = #selector(showOverflowMenu(_:))
        overflow.isHidden = true

        crumbs.orientation = .horizontal
        crumbs.spacing = 0
        crumbs.alignment = .centerY
        crumbs.translatesAutoresizingMaskIntoConstraints = false
        crumbs.setHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(crumbs)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.delegate = self
        field.isHidden = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            crumbs.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            crumbs.centerYAnchor.constraint(equalTo: centerYAnchor),
            crumbs.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            field.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = (isEditing ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    func setURL(_ url: URL) {
        self.url = url
        iconView.image = IconCache.shared.icon(for: url)
        rebuild()
        if isEditing { endEditing(cancel: true) }
    }

    /// Zeigt statt eines Pfads einen Text an (z. B. bei Suchergebnissen).
    func setSearchTitle(_ title: String) {
        clearCrumbs()
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        crumbs.addArrangedSubview(label)
    }

    private func clearCrumbs() {
        crumbs.arrangedSubviews.forEach { $0.removeFromSuperview() }
        segments = []
    }

    private func rebuild() {
        clearCrumbs()
        crumbs.addArrangedSubview(overflow)
        var chain: [URL] = []
        var u = url.standardizedFileURL
        while true {
            chain.insert(u, at: 0)
            if u.path == "/" || Trash.isRoot(u) { break }
            let parent = u.deletingLastPathComponent()
            if parent.path == u.path { break }
            u = parent
        }
        for (i, seg) in chain.enumerated() {
            let b = NSButton(title: Format.displayName(seg), target: self, action: #selector(segmentClicked(_:)))
            b.bezelStyle = .inline
            b.isBordered = false
            b.font = .systemFont(ofSize: 13)
            b.tag = i
            b.lineBreakMode = .byTruncatingMiddle
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            (b.cell as? NSButtonCell)?.representedObject = seg

            let c = NSButton(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Unterordner")!,
                             target: self, action: #selector(chevronClicked(_:)))
            c.bezelStyle = .inline
            c.isBordered = false
            c.imageScaling = .scaleProportionallyDown
            c.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
            c.contentTintColor = .secondaryLabelColor
            (c.cell as? NSButtonCell)?.representedObject = seg
            c.widthAnchor.constraint(equalToConstant: 16).isActive = true

            crumbs.addArrangedSubview(b)
            crumbs.addArrangedSubview(c)
            segments.append((b, c))
        }
        needsLayout = true
    }

    /// Bei Platzmangel werden vordere Segmente ausgeblendet und über "«" erreichbar.
    override func layout() {
        super.layout()
        guard !segments.isEmpty else { return }
        let available = bounds.width - 36
        segments.forEach { $0.button.isHidden = false; $0.chevron.isHidden = false }
        overflow.isHidden = true
        func width() -> CGFloat {
            crumbs.arrangedSubviews.filter { !$0.isHidden }.reduce(0) { $0 + $1.fittingSize.width }
        }
        var i = 0
        while width() > available && i < segments.count - 1 {
            segments[i].button.isHidden = true
            segments[i].chevron.isHidden = true
            overflow.isHidden = false
            i += 1
        }
    }

    @objc private func segmentClicked(_ sender: NSButton) {
        guard let u = (sender.cell as? NSButtonCell)?.representedObject as? URL else { return }
        onNavigate?(u)
    }

    @objc private func chevronClicked(_ sender: NSButton) {
        guard let u = (sender.cell as? NSButtonCell)?.representedObject as? URL else { return }
        let menu = NSMenu()
        let subdirs = ((try? FileManager.default.contentsOfDirectory(
            at: u, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: Preferences.showHidden ? [] : [.skipsHiddenFiles])) ?? [])
            .filter {
                let v = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                return v?.isDirectory == true && v?.isPackage != true
            }
            .sorted { Format.displayName($0).localizedStandardCompare(Format.displayName($1)) == .orderedAscending }
        if subdirs.isEmpty {
            let empty = NSMenuItem(title: "Keine Unterordner", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for d in subdirs {
            let item = NSMenuItem(title: Format.displayName(d), action: #selector(menuNavigate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = d
            item.image = IconCache.shared.icon(for: d)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 6), in: sender)
    }

    @objc private func showOverflowMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for seg in segments where seg.button.isHidden {
            guard let u = (seg.button.cell as? NSButtonCell)?.representedObject as? URL else { continue }
            let item = NSMenuItem(title: Format.displayName(u), action: #selector(menuNavigate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = u
            item.image = IconCache.shared.icon(for: u)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 6), in: sender)
    }

    @objc private func menuNavigate(_ sender: NSMenuItem) {
        if let u = sender.representedObject as? URL { onNavigate?(u) }
    }

    // MARK: Texteingabe

    override func mouseDown(with event: NSEvent) {
        beginEditing()
    }

    func beginEditing() {
        guard !isEditing else { window?.makeFirstResponder(field); field.currentEditor()?.selectAll(nil); return }
        isEditing = true
        editCancelled = false
        crumbs.isHidden = true
        field.isHidden = false
        field.stringValue = url.path
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        needsDisplay = true
    }

    private func endEditing(cancel: Bool) {
        guard isEditing else { return }
        isEditing = false
        editCancelled = cancel
        field.isHidden = true
        crumbs.isHidden = false
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            endEditing(cancel: true)
            window?.makeFirstResponder(nil)
            NotificationCenter.default.post(name: .addressBarDidFinish, object: self)
            return true
        case #selector(NSResponder.insertTab(_:)):
            complete(textView)
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        endEditing(cancel: true)
    }

    private func commit() {
        let raw = field.stringValue.trimmingCharacters(in: .whitespaces)
        let path = (raw as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            NSSound.beep()
            let alert = NSAlert()
            alert.messageText = "„\(raw)“ wurde nicht gefunden."
            alert.informativeText = "Überprüfe die Schreibweise und versuche es erneut."
            alert.runModal()
            return
        }
        let target = URL(fileURLWithPath: path)
        endEditing(cancel: false)
        NotificationCenter.default.post(name: .addressBarDidFinish, object: self)
        if isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: path) {
            onNavigate?(target)
        } else {
            onOpenFile?(target)
        }
    }

    /// Tab vervollständigt den Pfad (eindeutiger Unterordner).
    private func complete(_ textView: NSTextView) {
        let raw = textView.string
        let expanded = (raw as NSString).expandingTildeInPath
        let dir = raw.hasSuffix("/") ? expanded : (expanded as NSString).deletingLastPathComponent
        let prefix = raw.hasSuffix("/") ? "" : (expanded as NSString).lastPathComponent
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { NSSound.beep(); return }
        let matches = names.filter { $0.lowercased().hasPrefix(prefix.lowercased()) && (prefix.hasPrefix(".") || !$0.hasPrefix(".")) }
            .sorted()
        guard let first = matches.first else { NSSound.beep(); return }
        func commonPrefix(_ a: String, _ b: String) -> String {
            String(a.prefix(zip(a.lowercased(), b.lowercased()).prefix { $0 == $1 }.count))
        }
        let common = matches.dropFirst().reduce(first, commonPrefix)
        var result = (dir as NSString).appendingPathComponent(matches.count == 1 ? first : (common.isEmpty ? prefix : common))
        var isDir: ObjCBool = false
        if matches.count == 1, FileManager.default.fileExists(atPath: result, isDirectory: &isDir), isDir.boolValue {
            result += "/"
        }
        textView.string = result
        textView.setSelectedRange(NSRange(location: (result as NSString).length, length: 0))
    }
}

extension Notification.Name {
    static let addressBarDidFinish = Notification.Name("FinderXAddressBarDidFinish")
}
