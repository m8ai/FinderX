import AppKit

/// Einstellungsfenster (⌘,). Jede Änderung gilt sofort in allen Tabs.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private let folderPopup = NSPopUpButton()
    private let startPopup = NSPopUpButton()
    private let tabPopup = NSPopUpButton()
    private let accessLabel = NSTextField(labelWithString: "")
    private var checks: [(button: NSButton, get: () -> Bool, set: (Bool) -> Void)] = []
    private var observer: NSObjectProtocol?

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Einstellungen"
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        super.init(window: window)

        startPopup.addItems(withTitles: ["Letzte Sitzung (Fenster und Tabs)", "Startordner"])
        startPopup.target = self
        startPopup.action = #selector(startChanged(_:))
        folderPopup.target = self
        folderPopup.action = #selector(folderChanged(_:))
        tabPopup.addItems(withTitles: ["Aktuellen Ordner", "Startordner"])
        tabPopup.target = self
        tabPopup.action = #selector(tabChanged(_:))

        let show = [
            check("Dateiendungen", { Preferences.showExtensions }, { Preferences.showExtensions = $0 }),
            check("Ausgeblendete Elemente", { Preferences.showHidden }, { Preferences.showHidden = $0 }),
            check("Ordnergrößen berechnen", { Preferences.computeFolderSizes }, { Preferences.computeFolderSizes = $0 }),
        ]
        let contents = check("Auch Dateiinhalte durchsuchen", { Preferences.searchesContents },
                             { Preferences.searchesContents = $0 })
        let hint = self.hint("Inhalte findet Spotlight. Laufwerke und Ordner ohne Spotlight-Index werden nur nach Namen durchsucht.")
        let accessButton = NSButton(title: "Systemeinstellungen öffnen …", target: self, action: #selector(openAccess(_:)))
        let accessHint = self.hint("Damit fragt macOS nicht mehr für jeden Ordner einzeln. Nach dem Einschalten FinderX neu starten.")

        let grid = NSGridView(views: [
            [label("Beim Start öffnen:"), startPopup],
            [label("Startordner:"), folderPopup],
            [label("Neue Tabs zeigen:"), tabPopup],
            [label("Anzeigen:"), show[0]],
            [NSGridCell.emptyContentView, show[1]],
            [NSGridCell.emptyContentView, show[2]],
            [label("Suche mit Enter:"), contents],
            [NSGridCell.emptyContentView, hint],
            [label("Festplattenvollzugriff:"), accessLabel],
            [NSGridCell.emptyContentView, accessButton],
            [NSGridCell.emptyContentView, accessHint],
        ])
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.row(at: 3).topPadding = 10
        grid.row(at: 6).topPadding = 10
        grid.row(at: 8).topPadding = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 30),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -30),
        ])
        window.contentView = content
        window.setContentSize(content.fittingSize)
        window.center()

        update()
        observer = NotificationCenter.default.addObserver(forName: Preferences.didChange, object: nil,
                                                          queue: .main) { [weak self] _ in self?.update() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }

    private func hint(_ text: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = 300
        return l
    }

    private func check(_ title: String, _ get: @escaping () -> Bool, _ set: @escaping (Bool) -> Void) -> NSButton {
        let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(checkChanged(_:)))
        checks.append((b, get, set))
        return b
    }

    /// Zeigt den gespeicherten Stand (Einstellungen lassen sich auch über Menüs ändern).
    private func update() {
        for c in checks { c.button.state = c.get() ? .on : .off }
        accessLabel.stringValue = Privacy.hasFullDiskAccess ? "Erteilt" : "Nicht erteilt"
        startPopup.selectItem(at: Preferences.restoresSession ? 0 : 1)
        tabPopup.selectItem(at: Preferences.newTabsOpenStartFolder ? 1 : 0)

        let home = FileManager.default.homeDirectoryForCurrentUser
        let current = Preferences.startFolder
        var folders = [home] + ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0) }
        if !folders.contains(where: { $0.path == current.path }) { folders.append(current) }
        folderPopup.removeAllItems()
        for url in folders {
            let i = NSMenuItem(title: Format.displayName(url), action: nil, keyEquivalent: "")
            i.representedObject = url
            i.image = IconCache.shared.icon(for: url)
            i.toolTip = url.path
            folderPopup.menu?.addItem(i)
            if url.path == current.path { folderPopup.select(i) }
        }
        folderPopup.menu?.addItem(.separator())
        folderPopup.menu?.addItem(NSMenuItem(title: "Anderer Ordner …", action: nil, keyEquivalent: ""))
    }

    @objc private func checkChanged(_ sender: NSButton) {
        checks.first { $0.button === sender }?.set(sender.state == .on)
    }

    @objc private func openAccess(_ sender: Any?) { Privacy.openSystemSettings() }

    @objc private func startChanged(_ sender: NSPopUpButton) { Preferences.restoresSession = sender.indexOfSelectedItem == 0 }
    @objc private func tabChanged(_ sender: NSPopUpButton) { Preferences.newTabsOpenStartFolder = sender.indexOfSelectedItem == 1 }

    @objc private func folderChanged(_ sender: NSPopUpButton) {
        if let url = sender.selectedItem?.representedObject as? URL { Preferences.startFolder = url; return }
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = Preferences.startFolder
        panel.prompt = "Auswählen"
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { Preferences.startFolder = url } else { self?.update() }
        }
    }
}
