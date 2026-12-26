import AppKit

/// Flacher Knopf mit Hover-Hintergrund, wie die Schaltflächen im Windows-11-Explorer.
class HoverButton: NSButton {
    private var hovering = false { didSet { updateBackground() } }
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 5
        setButtonType(.momentaryChange)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { hovering = isEnabled }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override var isEnabled: Bool {
        didSet { if !isEnabled { hovering = false } }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = hovering
                ? NSColor.labelColor.withAlphaComponent(0.08).cgColor
                : NSColor.clear.cgColor
        }
    }
}

/// Knopf im Menüband: Symbol (in einem festen 20-pt-Platz) und Beschriftung als Block
/// senkrecht zentriert, alle Beschriftungen auf derselben Linie.
final class RibbonButton: HoverButton {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var width: NSLayoutConstraint!

    /// Wie viel Platz die Knöpfe bekommen, je nach Breite des Menübands.
    enum Density { case regular, tight, iconOnly }

    func width(_ density: Density) -> CGFloat {
        let text = ceil(label.fittingSize.width)
        switch density {
        case .regular: return max(58, text + 14)
        case .tight: return max(32, text + 6)
        case .iconOnly: return 32
        }
    }

    private(set) var density = Density.regular

    func apply(_ density: Density) {
        self.density = density
        label.isHidden = density == .iconOnly
        width.constant = width(density)
    }

    init(title: String, symbol: String) {
        super.init(frame: .zero)
        self.title = ""
        setAccessibilityLabel(title)
        toolTip = title

        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        iconView.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        iconView.imageScaling = .scaleNone
        label.stringValue = title
        label.font = .systemFont(ofSize: 11)
        label.alignment = .center

        let column = NSStackView(views: [iconView, label])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 3
        column.translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        width = widthAnchor.constraint(equalToConstant: 58)
        NSLayoutConstraint.activate([
            iconView.heightAnchor.constraint(equalToConstant: 20),
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.centerYAnchor.constraint(equalTo: centerYAnchor),
            width,
        ])
        apply(.regular)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isEnabled: Bool {
        didSet { updateColors() }
    }

    /// Klicks auf Symbol oder Text gehen an den Knopf selbst.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let sv = superview else { return nil }
        return frame.contains(sv.convert(point, to: sv)) && !isHidden ? self : nil
    }

    private func updateColors() {
        let color: NSColor = isEnabled ? .labelColor : .tertiaryLabelColor
        iconView.contentTintColor = color
        label.textColor = color
    }
}

/// Menüband (Befehlsleiste) im Stil von Windows 11.
final class CommandBar: NSView {
    private weak var browser: BrowserViewController?
    private var selectionButtons: [NSButton] = []
    private var singleSelectionButtons: [NSButton] = []
    private var pasteButton: NSButton!
    private var restoreButton: NSButton!
    /// Nur im Papierkorb bzw. nur außerhalb sichtbar.
    private var trashViews: [NSView] = []
    private var normalViews: [NSView] = []
    private let stack = NSStackView()

    init(browser: BrowserViewController) {
        self.browser = browser
        super.init(frame: .zero)

        stack.orientation = .horizontal
        stack.spacing = 2
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])

        let new = menuButton("Neu", "plus.circle", #selector(showNewMenu(_:)))
        restoreButton = button("Zurücklegen", "arrow.uturn.backward", #selector(BrowserViewController.restoreFromTrash(_:)))
        let empty = button("Papierkorb leeren", "trash.slash", #selector(BrowserViewController.emptyTrash(_:)))
        trashViews = [restoreButton, empty]
        ([new] + trashViews + [separator()]).forEach(stack.addArrangedSubview)

        let cut = button("Ausschneiden", "scissors", #selector(BrowserViewController.cut(_:)))
        let copy = button("Kopieren", "doc.on.doc", #selector(BrowserViewController.copy(_:)))
        pasteButton = button("Einfügen", "doc.on.clipboard", #selector(BrowserViewController.paste(_:)))
        let rename = button("Umbenennen", "character.cursor.ibeam", #selector(BrowserViewController.renameSelection(_:)))
        let share = button("Teilen", "square.and.arrow.up", #selector(BrowserViewController.share(_:)))
        let delete = button("Löschen", "trash", #selector(BrowserViewController.moveToTrash(_:)))
        [cut, copy, pasteButton, rename, share, delete].forEach(stack.addArrangedSubview)
        selectionButtons = [cut, copy, share, delete]
        singleSelectionButtons = [rename]

        stack.addArrangedSubview(separator())
        stack.addArrangedSubview(menuButton("Sortieren", "arrow.up.arrow.down", #selector(showSortMenu(_:))))
        stack.addArrangedSubview(menuButton("Anzeigen", "eye", #selector(showViewMenu(_:))))
        stack.addArrangedSubview(separator())
        let terminal = button("Terminal", "terminal", #selector(BrowserViewController.openInTerminal(_:)))
        stack.addArrangedSubview(terminal)
        stack.addArrangedSubview(button("Eigenschaften", "info.circle", #selector(BrowserViewController.showProperties(_:))))
        stack.addArrangedSubview(menuButton("Mehr", "ellipsis", #selector(showMoreMenu(_:)), chevron: false))
        normalViews = [new, pasteButton, rename, share, terminal]
        trashViews.forEach { $0.isHidden = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(selectionCount: Int, canPaste: Bool, inTrash: Bool, canRestore: Bool) {
        for v in trashViews where v.isHidden == inTrash { v.isHidden = !inTrash }
        for v in normalViews where v.isHidden != inTrash { v.isHidden = inTrash }
        restoreButton.isEnabled = canRestore
        selectionButtons.forEach { $0.isEnabled = selectionCount > 0 }
        singleSelectionButtons.forEach { $0.isEnabled = selectionCount == 1 }
        pasteButton.isEnabled = canPaste
    }

    /// Wird es schmal, rücken die Knöpfe zusammen und verlieren dann von rechts nach links die Beschriftung.
    /// Ohne das würde das Menüband dem Fenster eine Mindestbreite aufzwingen.
    override func layout() {
        let visible = stack.arrangedSubviews.filter { !$0.isHidden }
        let buttons = visible.compactMap { $0 as? RibbonButton }
        let rest = CGFloat(visible.count - buttons.count) * 9 + CGFloat(visible.count - 1) * stack.spacing
            + stack.edgeInsets.left + stack.edgeInsets.right
        func total(_ densities: [RibbonButton.Density]) -> CGFloat {
            rest + zip(buttons, densities).reduce(0) { $0 + $1.0.width($1.1) }
        }
        var densities = buttons.map { _ in RibbonButton.Density.regular }
        if total(densities) > bounds.width { densities = buttons.map { _ in .tight } }
        var next = buttons.count
        while next > 0, total(densities) > bounds.width {
            next -= 1
            densities[next] = .iconOnly
        }
        for (button, density) in zip(buttons, densities) where button.density != density { button.apply(density) }
        super.layout()
    }

    // MARK: Bausteine

    private func button(_ title: String, _ symbol: String, _ action: Selector) -> NSButton {
        let b = RibbonButton(title: title, symbol: symbol)
        b.target = browser
        b.action = action
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 46).isActive = true
        return b
    }

    private func menuButton(_ title: String, _ symbol: String, _ action: Selector, chevron: Bool = true) -> NSButton {
        let b = button(chevron ? title + " ▾" : title, symbol, action)
        b.target = self
        return b
    }

    private func separator() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.heightAnchor.constraint(equalToConstant: 30).isActive = true
        box.widthAnchor.constraint(equalToConstant: 9).isActive = true
        return box
    }

    private func item(_ title: String, _ symbol: String?, _ action: Selector, state: Bool? = nil,
                      object: Any? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = browser
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        if let state { i.state = state ? .on : .off }
        i.representedObject = object
        return i
    }

    private func pop(_ menu: NSMenu, under sender: NSView) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.height + 2 : -2), in: sender)
    }

    // MARK: Menüs

    @objc private func showNewMenu(_ sender: NSButton) {
        let m = NSMenu()
        m.addItem(item("Ordner", "folder", #selector(BrowserViewController.newFolder(_:))))
        m.addItem(item("Textdokument", "doc.text", #selector(BrowserViewController.newTextFile(_:))))
        pop(m, under: sender)
    }

    @objc private func showSortMenu(_ sender: NSButton) {
        guard let browser else { return }
        let (key, ascending) = browser.currentSort
        let m = NSMenu()
        for col in FileColumn.allCases {
            m.addItem(item(col.title, nil, #selector(BrowserViewController.sortBy(_:)),
                           state: col.rawValue == key, object: col.rawValue))
        }
        m.addItem(.separator())
        m.addItem(item("Aufsteigend", nil, #selector(BrowserViewController.sortAscending(_:)), state: ascending))
        m.addItem(item("Absteigend", nil, #selector(BrowserViewController.sortDescending(_:)), state: !ascending))
        m.addItem(.separator())
        let group = NSMenuItem(title: "Gruppieren nach", action: nil, keyEquivalent: "")
        group.submenu = browser.fileList.groupMenu()
        m.addItem(group)
        pop(m, under: sender)
    }

    @objc private func showViewMenu(_ sender: NSButton) {
        let m = NSMenu()
        for mode in ViewMode.allCases {
            m.addItem(item(mode.title, mode.symbol, #selector(BrowserViewController.setViewMode(_:)),
                           state: browser?.fileList.mode == mode, object: mode.rawValue))
        }
        m.addItem(.separator())
        m.addItem(item("Seitenleiste", "sidebar.left", #selector(BrowserViewController.toggleSidebar(_:)),
                       state: Preferences.showSidebar))
        m.addItem(item("Vorschaufenster (Alt+P)", "sidebar.right", #selector(BrowserViewController.togglePreviewPane(_:)),
                       state: Preferences.showPreviewPane))
        m.addItem(item("Ausgeblendete Elemente", "eye.slash", #selector(BrowserViewController.toggleHidden(_:)),
                       state: Preferences.showHidden))
        m.addItem(item("Dateiendungen", "textformat", #selector(BrowserViewController.toggleExtensions(_:)),
                       state: Preferences.showExtensions))
        m.addItem(item("Ordnergrößen berechnen", "scalemass", #selector(BrowserViewController.toggleFolderSizes(_:)),
                       state: Preferences.computeFolderSizes))
        m.addItem(.separator())
        m.addItem(item("Vorschau (Leertaste)", "eye", #selector(BrowserViewController.quickLook(_:))))
        m.addItem(item("Aktualisieren (F5)", "arrow.clockwise", #selector(BrowserViewController.refresh(_:))))
        pop(m, under: sender)
    }

    @objc private func showMoreMenu(_ sender: NSButton) {
        let m = NSMenu()
        m.addItem(item("Alles auswählen", "checkmark.circle", #selector(BrowserViewController.selectAll(_:))))
        m.addItem(item("Auswahl aufheben", "circle", #selector(BrowserViewController.selectNone(_:))))
        m.addItem(item("Auswahl umkehren", "circle.lefthalf.filled", #selector(BrowserViewController.invertSelection(_:))))
        m.addItem(.separator())
        m.addItem(item("Kopieren nach …", "doc.on.doc", #selector(BrowserViewController.copyTo(_:))))
        m.addItem(item("Verschieben nach …", "folder", #selector(BrowserViewController.moveTo(_:))))
        m.addItem(item("Komprimieren (ZIP)", "doc.zipper", #selector(BrowserViewController.compressSelection(_:))))
        m.addItem(item("Alle extrahieren", "arrow.up.bin", #selector(BrowserViewController.extractSelection(_:))))
        m.addItem(.separator())
        m.addItem(item("Als Pfad kopieren", "link", #selector(BrowserViewController.copyPath(_:))))
        m.addItem(item("Im Finder zeigen", "macwindow", #selector(BrowserViewController.revealInFinder(_:))))
        m.addItem(item("An Seitenleiste anheften", "pin", #selector(BrowserViewController.pinToQuickAccess(_:))))
        m.addItem(.separator())
        m.addItem(item("Endgültig löschen …", "trash.slash", #selector(BrowserViewController.deletePermanently(_:))))
        m.addItem(.separator())
        let settings = item("Einstellungen …", "gearshape", #selector(AppDelegate.showSettings(_:)))
        settings.target = nil // gehört der App, nicht dem Tab
        m.addItem(settings)
        pop(m, under: sender)
    }
}

/// Statusleiste unten: Anzahl Elemente, Auswahl, laufende Vorgänge.
final class StatusBar: NSView {
    private let left = NSTextField(labelWithString: "")
    private let right = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()

    override init(frame: NSRect) {
        super.init(frame: frame)
        for l in [left, right] {
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            l.lineBreakMode = .byTruncatingTail
            l.translatesAutoresizingMaskIntoConstraints = false
            addSubview(l)
        }
        right.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.trailingAnchor.constraint(equalTo: spinner.leadingAnchor, constant: -6),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setInfo(_ text: String) { left.stringValue = text }

    func setActivity(_ text: String?, busy: Bool = true) {
        right.stringValue = text ?? ""
        if text == nil || !busy { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }
    }
}
