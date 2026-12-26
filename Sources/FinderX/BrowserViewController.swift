import AppKit
import Quartz

/// Ein Tab: links die Seitenleiste über die volle Fensterhöhe, rechts Navigationszeile, Menüband, Dateiliste, Statusleiste.
final class BrowserViewController: NSSplitViewController, NSMenuItemValidation, NSSearchFieldDelegate {
    private(set) var currentURL: URL
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []

    typealias History = (back: [URL], forward: [URL])
    var history: History {
        get { (backStack, forwardStack) }
        set { (backStack, forwardStack) = newValue; updateNavButtons() }
    }
    var titleDidChange: ((String, URL?) -> Void)?

    private let addressBar = AddressBar()
    private lazy var commandBar = CommandBar(browser: self)
    let sidebar = SidebarController()
    private(set) lazy var sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
    let fileList = FileListController()
    private let statusBar = StatusBar()
    private let searchField = NSSearchField()
    /// Dateiliste und Vorschaufenster
    private let contentSplit = ContentSplitView()
    private let previewPane = PreviewPane()
    /// Ordner, der gerade geladen wird (für schnelle Folgenavigation).
    private var pendingURL: URL?
    private var loadGeneration = 0
    private var isLoading = false
    /// Inhalt des aktuellen Ordners, damit ein erneutes Laden nur Änderungen lesen muss.
    private var folderItems: [FileItem] = []
    /// Ein Ladevorgang läuft; weitere Änderungen auf der Platte werden danach nachgeholt.
    private var loadInFlight = false
    private var refreshAgain = false
    private var backButton: NSButton!
    private var forwardButton: NSButton!
    private var upButton: NSButton!

    private let watcher = DirectoryWatcher()
    private var watchedURL: URL?
    private var search: FolderSearch?
    private(set) var isSearching = false
    private var observers: [NSObjectProtocol] = []
    private var didInitialLayout = false

    init(initialURL: URL) {
        currentURL = initialURL.standardizedFileURL
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Aufbau

    override func loadView() {
        super.loadView()
        splitView.dividerStyle = .thin
        sidebar.browser = self
        fileList.browser = self
        sidebarItem.minimumThickness = 170
        sidebarItem.maximumThickness = 500
        sidebarItem.isCollapsed = !Preferences.showSidebar
        addSplitViewItem(sidebarItem)
        let content = NSViewController()
        content.view = contentView()
        content.addChild(fileList)
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 360
        addSplitViewItem(contentItem)
        view.frame.size = NSSize(width: 1100, height: 680)
    }

    private func contentView() -> NSView {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 680))

        backButton = navButton("arrow.left", "Zurück (Alt+←)", #selector(goBack(_:)))
        forwardButton = navButton("arrow.right", "Vorwärts (Alt+→)", #selector(goForward(_:)))
        upButton = navButton("arrow.up", "Übergeordneter Ordner (Alt+↑)", #selector(goUp(_:)))
        let refreshButton = navButton("arrow.clockwise", "Aktualisieren (F5)", #selector(refresh(_:)))

        addressBar.onNavigate = { [weak self] url in self?.navigate(to: url) }
        addressBar.onOpenFile = { url in NSWorkspace.shared.open(url) }
        addressBar.setContentHuggingPriority(.defaultLow, for: .horizontal)

        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchFieldAction(_:))
        searchField.sendsWholeSearchString = true // Aktion nur bei Enter/Löschen
        searchField.translatesAutoresizingMaskIntoConstraints = false
        // Wird es eng, gibt zuerst das Suchfeld nach, damit der Pfad lesbar bleibt.
        let searchWidth = searchField.widthAnchor.constraint(equalToConstant: 240)
        searchWidth.priority = .init(400)
        searchField.setContentCompressionResistancePriority(.init(300), for: .horizontal)
        NSLayoutConstraint.activate([
            searchWidth,
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
            addressBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
        ])
        searchField.controlSize = .large

        let navRow = NSStackView(views: [backButton, forwardButton, upButton, refreshButton, addressBar, searchField])
        navRow.orientation = .horizontal
        navRow.spacing = 4
        navRow.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 4, right: 10)
        navRow.setCustomSpacing(10, after: refreshButton)
        navRow.setCustomSpacing(10, after: addressBar)

        let topSeparator = separator()
        let bottomSeparator = separator()

        contentSplit.addArrangedSubview(fileList.view)
        contentSplit.addArrangedSubview(previewPane)
        contentSplit.setHoldingPriority(.init(250), forSubviewAt: 0)
        contentSplit.setHoldingPriority(.init(255), forSubviewAt: 1)
        previewPane.isHidden = !Preferences.showPreviewPane

        for v in [navRow, commandBar, topSeparator, contentSplit, bottomSeparator, statusBar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            navRow.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            navRow.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            navRow.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            commandBar.topAnchor.constraint(equalTo: navRow.bottomAnchor),
            commandBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            commandBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topSeparator.topAnchor.constraint(equalTo: commandBar.bottomAnchor),
            topSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentSplit.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
            contentSplit.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentSplit.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomSeparator.topAnchor.constraint(equalTo: contentSplit.bottomAnchor),
            bottomSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.topAnchor.constraint(equalTo: bottomSeparator.bottomAnchor),
            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        return root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let start = currentURL
        loadDirectory(start, initial: true) { [weak self] ok in
            if !ok { self?.loadDirectory(FileManager.default.homeDirectoryForCurrentUser, initial: true) }
        }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: Preferences.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.preferencesChanged()
        })
        observers.append(nc.addObserver(forName: FileClipboard.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.fileList.refreshCutState()
            self?.updateCommandState()
        })
        observers.append(nc.addObserver(forName: .addressBarDidFinish, object: addressBar, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.fileList.focus()
        })
        observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.updateCommandState() // Zwischenablage könnte sich in einer anderen App geändert haben
        })
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !didInitialLayout else { return }
        didInitialLayout = true
        // Standardbreite des Navigationsbereichs, sofern der Nutzer sie nicht selbst gezogen hat.
        DispatchQueue.main.async { [weak self] in
            self?.positionSidebarDivider()
            self?.positionPreviewDivider()
        }
        fileList.focus()
        sidebar.reveal(currentURL)
    }

    func tearDown() {
        watcher.stop()
        watchedURL = nil
        fileList.cancelFolderSizes()
        search?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
           panel.dataSource === fileList {
            panel.orderOut(nil)
        }
    }

    private func navButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let b = HoverButton()
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        b.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        b.imagePosition = .imageOnly
        b.toolTip = tip
        b.target = self
        b.action = action
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 28).isActive = true
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return b
    }

    private func separator() -> NSBox {
        let b = NSBox()
        b.boxType = .separator
        return b
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard didInitialLayout, !sidebarItem.isCollapsed, NSApp.currentEvent?.type == .leftMouseDragged else { return }
        UserDefaults.standard.set(Double(sidebar.view.frame.width), forKey: "sidebarWidth")
    }

    /// Ausgeblendet wird nur über Knopf, Menü oder Tastenkürzel, nicht durch Ziehen: So ist es in allen Tabs gleich.
    override func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    private func positionSidebarDivider() {
        guard !sidebarItem.isCollapsed else { return }
        let width = UserDefaults.standard.double(forKey: "sidebarWidth")
        splitView.setPosition(width >= sidebarItem.minimumThickness ? width : 230, ofDividerAt: 0)
    }

    private func positionPreviewDivider() {
        guard !previewPane.isHidden else { return }
        let width = UserDefaults.standard.double(forKey: "previewWidth")
        contentSplit.setPosition(contentSplit.bounds.width - (width >= 200 ? width : 320), ofDividerAt: 0)
    }

    // MARK: Navigation

    func navigate(to url: URL, recordHistory: Bool = true, select: [URL]? = nil) {
        var target = Trash.isRoot(url) ? Trash.home : url.standardizedFileURL
        if let resolved = try? URL(resolvingAliasFileAt: target), resolved != target { target = resolved.standardizedFileURL }
        if isSearching { endSearch(reload: false) }
        let from = pendingURL ?? currentURL
        guard target != from || !recordHistory else {
            reloadDirectory(select: select, keepSelection: select == nil); return
        }
        // Beim Hochgehen den Ordner markieren, aus dem man kommt (wie im Explorer).
        let selection = select ?? (from.deletingLastPathComponent().standardizedFileURL == target ? [from] : nil)
        transition(to: target, select: selection) {
            if recordHistory {
                self.backStack.append(from)
                self.forwardStack.removeAll()
            }
        }
    }

    /// Wechselt den Ordner. Der Verlauf wird sofort angepasst und bei einem Ladefehler zurückgesetzt.
    private func transition(to url: URL, select: [URL]?, history: () -> Void) {
        let snapshot = (backStack, forwardStack)
        history()
        pendingURL = url
        updateNavButtons()
        loadDirectory(url, select: select) { [weak self] ok in
            guard let self else { return }
            if !ok { (self.backStack, self.forwardStack) = snapshot }
            self.pendingURL = nil
            self.updateNavButtons()
        }
    }

    /// Lädt einen Ordner im Hintergrund. `completion` meldet Erfolg; überholte Ladevorgänge melden nichts.
    private func loadDirectory(_ url: URL, select: [URL]? = nil, keepSelection: Bool = false,
                               initial: Bool = false, reuse: Bool = true, completion: ((Bool) -> Void)? = nil) {
        loadGeneration += 1
        loadInFlight = true
        let generation = loadGeneration
        let showHidden = Preferences.showHidden
        let isNewFolder = url != currentURL || initial
        if isNewFolder {
            isLoading = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.loadGeneration == generation, self.isLoading else { return }
                self.statusBar.setActivity("„\(Format.displayName(url))“ wird geladen …")
            }
        }
        let known = reuse && !isNewFolder ? folderItems : []
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                Trash.isRoot(url) ? try Trash.load(showHidden: showHidden, reusing: known)
                                  : try FileItem.load(directory: url, showHidden: showHidden, reusing: known)
            }
            DispatchQueue.main.async {
                guard let self, generation == self.loadGeneration else { return }
                self.loadInFlight = false
                if isNewFolder {
                    self.isLoading = false
                    self.statusBar.setActivity(nil)
                }
                switch result {
                case .failure(let error) where Trash.isRoot(url) && Trash.isAccessError(error):
                    // Kein Dialog: Der Tab bleibt im Papierkorb und erklärt dort, was fehlt.
                    self.apply(url, items: [], select: nil, keepSelection: false)
                    self.showTrashNotice(true)
                    completion?(true)
                case .failure(let error):
                    if isNewFolder { self.showAccessError(url, error) }
                    completion?(false)
                case .success(let items):
                    if keepSelection, select == nil, !isNewFolder, self.fileList.isRenaming {
                        self.refreshAgain = true // laufendes Umbenennen nicht stören, danach nachholen
                    } else {
                        self.apply(url, items: items, select: select, keepSelection: keepSelection)
                    }
                    completion?(true)
                }
                if self.refreshAgain { self.directoryChangedOnDisk() }
            }
        }
    }

    private func apply(_ url: URL, items: [FileItem], select: [URL]?, keepSelection: Bool) {
        if url != currentURL {
            fileList.cancelFolderSizes()
            searchField.stringValue = ""
            fileList.filter = ""
            refreshAgain = false
        }
        currentURL = url
        folderItems = items
        showTrashNotice(false)
        fileList.isTrash = Trash.isRoot(url)
        fileList.grouping = Preferences.grouping(for: url)
        fileList.setMode(Preferences.viewMode(for: url))
        fileList.setItems(items, select: select, keepSelection: keepSelection)
        addressBar.setURL(url)
        searchField.placeholderString = "Durchsuchen: \(Format.displayName(url))"
        updateTitle()
        updateNavButtons()
        if isViewLoaded, view.window != nil { sidebar.reveal(url) }
        if watchedURL != url {
            watchedURL = url
            watcher.watch(url) { [weak self] in self?.directoryChangedOnDisk() }
        }
        selectionChanged()
    }

    func reloadDirectory(select: [URL]? = nil, keepSelection: Bool = false, reuse: Bool = true,
                         completion: (() -> Void)? = nil) {
        guard !isSearching else { return }
        if !FileManager.default.fileExists(atPath: currentURL.path) {
            // Ordner wurde gelöscht oder umbenannt: zum nächsten existierenden Elternordner.
            var u = currentURL.deletingLastPathComponent()
            while !FileManager.default.fileExists(atPath: u.path) && u.path != "/" { u = u.deletingLastPathComponent() }
            navigate(to: u, recordHistory: false)
            return
        }
        loadDirectory(currentURL, select: select, keepSelection: select == nil ? keepSelection : false,
                      reuse: reuse) { ok in
            if ok { completion?() }
        }
    }

    private func directoryChangedOnDisk() {
        refreshAgain = fileList.isRenaming || loadInFlight
        if !refreshAgain { reloadDirectory(keepSelection: true) }
    }

    func renameDidEnd() {
        if refreshAgain { directoryChangedOnDisk() }
    }

    /// Hinweis in der leeren Liste, solange macOS den Papierkorb nicht freigibt.
    private(set) var trashNotice: NSView?

    private func showTrashNotice(_ show: Bool) {
        guard show != (trashNotice != nil) else { return }
        guard show else { trashNotice?.removeFromSuperview(); trashNotice = nil; return }
        let title = NSTextField(labelWithString: Trash.accessTitle)
        title.font = .boldSystemFont(ofSize: 14)
        title.alignment = .center
        let text = NSTextField(wrappingLabelWithString: Trash.accessText)
        text.textColor = .secondaryLabelColor
        text.alignment = .center
        text.isSelectable = false
        let settings = NSButton(title: "Systemeinstellungen öffnen", target: self, action: #selector(openPrivacySettings(_:)))
        let finder = NSButton(title: "Im Finder öffnen", target: self, action: #selector(openTrashInFinder(_:)))
        let buttons = NSStackView(views: [settings, finder])
        let stack = NSStackView(views: [title, text, buttons])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let host = fileList.view
        host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: host.centerYAnchor),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            stack.widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, constant: -32),
        ])
        trashNotice = stack
    }

    @objc private func openPrivacySettings(_ sender: Any?) { Privacy.openSystemSettings() }
    @objc private func openTrashInFinder(_ sender: Any?) { Trash.openInFinder() }

    private func showAccessError(_ url: URL, _ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Auf „\(Format.displayName(url))“ kann nicht zugegriffen werden."
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError {
            alert.informativeText = "Zugriff verweigert. Für geschützte Ordner braucht FinderX ggf. „Festplattenvollzugriff“ unter Systemeinstellungen › Datenschutz & Sicherheit."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Einstellungen öffnen")
            if alert.runModal() == .alertSecondButtonReturn { Privacy.openSystemSettings() }
        } else {
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    func updateTitle() {
        titleDidChange?(isSearching ? "Suche: \(searchField.stringValue)" : Format.displayName(currentURL), currentURL)
    }

    private func updateNavButtons() {
        backButton?.isEnabled = !backStack.isEmpty
        forwardButton?.isEnabled = !forwardStack.isEmpty
        upButton?.isEnabled = (pendingURL ?? currentURL).path != "/"
    }

    private func preferencesChanged() {
        if sidebarItem.isCollapsed == Preferences.showSidebar {
            sidebarItem.isCollapsed = !Preferences.showSidebar
            positionSidebarDivider()
        }
        if previewPane.isHidden == Preferences.showPreviewPane {
            previewPane.isHidden = !Preferences.showPreviewPane
            contentSplit.adjustSubviews()
            positionPreviewDivider()
            if Preferences.showPreviewPane { previewPane.show(fileList.selectedItems) } else { previewPane.clear() }
        }
        sidebar.reload()
        if !Preferences.computeFolderSizes { fileList.cancelFolderSizes() }
        fileList.refreshAll()
        reloadDirectory(keepSelection: true)
    }

    // MARK: Auswahl & Status

    func selectionChanged() {
        let total = fileList.items.count
        var text = Format.elements(total)
        let sel = fileList.selectedItems
        if !sel.isEmpty {
            text += "     \(sel.count == 1 ? "1 Element ausgewählt" : "\(sel.count) Elemente ausgewählt")"
            let sizes = sel.map { $0.isDirectory ? $0.folderSize : $0.fileSize }
            if !sizes.contains(where: { $0 == nil }) {
                text += "     " + Format.size(sizes.compactMap { $0 }.reduce(0, +))
            }
        }
        statusBar.setInfo(text)
        updateCommandState()
        if !previewPane.isHidden { previewPane.show(sel) }
    }

    private func updateCommandState() {
        commandBar.update(selectionCount: fileList.selectedItems.count,
                          canPaste: FileClipboard.shared.canPaste && !isSearching && !isInTrash,
                          inTrash: isInTrash, canRestore: canRestore)
    }

    /// Zeigt der Tab den Papierkorb oder einen gelöschten Ordner darin?
    var isInTrash: Bool { Trash.isRoot(currentURL) || Trash.contains(currentURL) }

    /// Zurücklegen geht nur für die gelöschten Elemente selbst, nicht für Teile davon.
    private var canRestore: Bool {
        !isSearching && Trash.isRoot(currentURL) && !fileList.selectedIndexes.isEmpty
    }

    var currentSort: (String, Bool) { (fileList.sortKey.rawValue, fileList.ascending) }

    /// Zielordner für Drops in die freie Fläche (nicht bei Suchergebnissen).
    var dropDirectory: URL? { isSearching ? nil : currentURL }

    func performDrop(_ info: NSDraggingInfo, into dir: URL) -> Bool {
        let op = DropHelper.operation(for: info, into: dir)
        guard !op.isEmpty else { return false }
        let sources = DropHelper.urls(from: info)
        if Trash.isRoot(dir) {
            FileOps.trash(sources, window: view.window) { [weak self] in self?.reloadDirectory(keepSelection: true) }
            return true
        }
        FileOps.transfer(sources, into: dir, move: op == .move, window: view.window,
                         completion: { [weak self] done in
                             guard let self else { return }
                             if dir.pathKey == self.currentURL.pathKey { self.reloadDirectory(select: done) }
                             else { self.reloadDirectory(keepSelection: true) }
                         })
        return true
    }

    func openTab(_ url: URL, inBackground: Bool = true) {
        guard let wc = view.window?.windowController as? BrowserWindowController else { return }
        WindowManager.shared.newTab(from: wc, url: url, select: !inBackground)
    }

    private var targetsForFolderAction: URL {
        if let item = fileList.selectedItems.first, fileList.selectedItems.count == 1, item.isFolder { return item.url }
        return currentURL
    }

    // MARK: Suche

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSSearchField === searchField else { return }
        if isSearching { endSearch(reload: true) }
        fileList.filter = searchField.stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === searchField else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            searchField.stringValue = ""
            if isSearching { endSearch(reload: true) }
            fileList.filter = ""
            fileList.focus()
            return true
        case #selector(NSResponder.moveDown(_:)):
            fileList.focus()
            if fileList.selectedIndexes.isEmpty, fileList.items.count > 0 {
                fileList.setSelection([0])
            }
            return true
        default:
            return false
        }
    }

    /// Enter im Suchfeld (oder Klick auf das Löschen-Kreuz).
    @objc private func searchFieldAction(_ sender: NSSearchField) {
        let q = sender.stringValue.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            if isSearching { endSearch(reload: true) }
            fileList.filter = ""
        } else {
            deepSearch(q)
        }
    }

    /// Enter im Suchfeld: rekursive Suche in allen Unterordnern.
    private func deepSearch(_ query: String) {
        search?.cancel()
        isSearching = true
        fileList.filter = ""
        fileList.isSearchResults = true
        fileList.cancelFolderSizes()
        fileList.setItems([])
        addressBar.setSearchTitle("Suchergebnisse für „\(query)“ in \(Format.displayName(currentURL))")
        statusBar.setActivity("Suche …")
        updateTitle()
        updateCommandState()

        let search = FolderSearch(
            root: currentURL, query: query, showHidden: Preferences.showHidden, contents: Preferences.searchesContents,
            onItems: { [weak self] in self?.fileList.appendItems($0) },
            onFinish: { [weak self] result in
                var text = "Suche beendet"
                if result.limited { text += " (auf \(FolderSearch.limit) Treffer begrenzt)" }
                if result.contentOnly > 0 { text += " · \(result.contentOnly) nur im Inhalt gefunden" }
                self?.statusBar.setActivity(text, busy: false)
            })
        self.search = search
        search.start()
    }

    private func endSearch(reload: Bool) {
        search?.cancel()
        search = nil
        guard isSearching else { return }
        isSearching = false
        fileList.isSearchResults = false
        statusBar.setActivity(nil)
        addressBar.setURL(currentURL)
        if reload { reloadDirectory() }
        updateTitle()
    }

    // MARK: Aktionen (Menüband, Menüleiste, Kontextmenü, Tastatur)

    @objc func openSelection(_ sender: Any?) {
        let sel = fileList.selectedItems
        guard !sel.isEmpty else { return }
        if sel.count == 1, sel[0].isFolder { navigate(to: sel[0].url); return }
        if sel.contains(where: { Trash.contains($0.url) }) { showProperties(sender); return } // wie im Windows-Papierkorb
        for item in sel {
            if item.isFolder {
                openTab(item.url)
            } else if let resolved = try? URL(resolvingAliasFileAt: item.url), resolved != item.url,
                      (try? resolved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      !NSWorkspace.shared.isFilePackage(atPath: resolved.path), sel.count == 1 {
                navigate(to: resolved) // Alias auf Ordner
            } else {
                NSWorkspace.shared.open(item.url)
            }
        }
    }

    @objc func openInNewTab(_ sender: Any?) {
        let folders = fileList.selectedItems.filter(\.isFolder)
        if folders.isEmpty { openTab(currentURL, inBackground: false) }
        for (i, f) in folders.enumerated() { openTab(f.url, inBackground: i < folders.count - 1) }
    }

    @objc func openContainingFolder(_ sender: Any?) {
        guard let item = fileList.selectedItems.first else { return }
        let target = item.url
        searchField.stringValue = ""
        navigate(to: target.deletingLastPathComponent(), select: [target])
    }

    @objc func cut(_ sender: Any?) {
        let urls = fileList.selectedURLs
        guard !urls.isEmpty else { return }
        FileClipboard.shared.cut(urls)
    }

    @objc func copy(_ sender: Any?) {
        let urls = fileList.selectedURLs
        guard !urls.isEmpty else { return }
        FileClipboard.shared.copy(urls)
    }

    @objc func paste(_ sender: Any?) {
        let target = ((sender as? NSMenuItem)?.representedObject as? URL) ?? currentURL
        guard !isSearching || (sender as? NSMenuItem)?.representedObject != nil, !isInTrash else { NSSound.beep(); return }
        let clip = FileClipboard.shared
        let sources = clip.urls
        guard !sources.isEmpty else { NSSound.beep(); return }
        let move = clip.isCut
        FileOps.transfer(sources, into: target, move: move, window: view.window,
                         completion: { [weak self] done in
                             // Nur leeren, wenn inzwischen nichts anderes kopiert wurde.
                             if move, clip.isCut { clip.finishCut() }
                             guard let self else { return }
                             if target.pathKey == self.currentURL.pathKey { self.reloadDirectory(select: done) }
                             else { self.reloadDirectory(keepSelection: true) }
                         })
    }

    @objc func renameSelection(_ sender: Any?) {
        guard fileList.selectedItems.count == 1, let url = fileList.selectedURLs.first, !Trash.contains(url) else { return }
        fileList.beginRename(url)
    }

    @objc func moveToTrash(_ sender: Any?) {
        let urls = fileList.selectedURLs
        guard !urls.isEmpty else { return }
        if urls.contains(where: Trash.contains) { deletePermanently(sender); return } // liegt schon im Papierkorb
        FileOps.trash(urls, window: view.window) { [weak self] in self?.showRemoval(of: urls) }
    }

    /// Gelöschte Einträge verschwinden lassen; Suchergebnisse werden dafür nicht neu gesucht.
    private func showRemoval(of urls: [URL]) {
        if isSearching {
            let removed = Set(urls.filter { !FileOps.exists($0) })
            fileList.setItems(fileList.items.filter { !removed.contains($0.url) })
        } else {
            reloadDirectory(keepSelection: true)
        }
    }

    @objc func restoreFromTrash(_ sender: Any?) {
        guard canRestore else { return }
        let items = fileList.selectedItems
        var plan = items.compactMap { item in item.origin.map { (trashed: item.url, origin: $0) } }
        let unknown = items.filter { $0.origin == nil }
        if !unknown.isEmpty {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "Zurücklegen"
            panel.message = unknown.count == 1
                ? "Der ursprüngliche Ort von „\(unknown[0].name)“ ist nicht bekannt. Wohin zurücklegen?"
                : "Der ursprüngliche Ort von \(unknown.count) Elementen ist nicht bekannt. Wohin zurücklegen?"
            if panel.runModal() == .OK, let dir = panel.url {
                plan += unknown.map { ($0.url, dir.appendingPathComponent($0.name)) }
            }
        }
        FileOps.restore(plan, window: view.window) { [weak self] _ in self?.reloadDirectory(keepSelection: true) }
    }

    @objc func emptyTrash(_ sender: Any?) {
        FileOps.emptyTrash(window: view.window) { [weak self] in self?.reloadDirectory(keepSelection: true) }
    }

    @objc func deletePermanently(_ sender: Any?) {
        let urls = fileList.selectedURLs
        guard !urls.isEmpty else { return }
        FileOps.deletePermanently(urls, window: view.window) { [weak self] in self?.showRemoval(of: urls) }
    }

    @objc func newFolder(_ sender: Any?) {
        guard !isSearching, !isInTrash, let url = FileOps.newFolder(in: currentURL, window: view.window) else { return }
        reloadDirectory(select: [url]) { [weak self] in self?.fileList.beginRename(url) }
    }

    @objc func newTextFile(_ sender: Any?) {
        guard !isSearching, !isInTrash, let url = FileOps.newTextFile(in: currentURL, window: view.window) else { return }
        reloadDirectory(select: [url]) { [weak self] in self?.fileList.beginRename(url) }
    }

    @objc func share(_ sender: Any?) {
        let urls = fileList.selectedURLs
        guard !urls.isEmpty else { return }
        if let button = sender as? NSView {
            Actions.share(urls, from: button)
        } else {
            let (anchorView, rect) = fileList.selectionAnchor
            Actions.share(urls, from: anchorView, rect: rect)
        }
    }

    @objc func copyPath(_ sender: Any?) {
        let urls = fileList.selectedURLs
        Actions.copyPaths(urls.isEmpty ? [currentURL] : urls)
        statusBar.setActivity("Pfad kopiert", busy: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.statusBar.setActivity(nil)
        }
    }

    @objc func openInTerminal(_ sender: Any?) {
        Actions.openInTerminal(targetsForFolderAction)
    }

    @objc func revealInFinder(_ sender: Any?) {
        let urls = fileList.selectedURLs
        Actions.revealInFinder(urls.isEmpty ? [currentURL] : urls)
    }

    @objc func showProperties(_ sender: Any?) {
        let urls = fileList.selectedURLs
        Actions.showProperties(urls.isEmpty ? [currentURL] : urls, window: view.window)
    }

    @objc func pinToQuickAccess(_ sender: Any?) {
        let url = targetsForFolderAction
        guard !Preferences.pinnedFolders.contains(url) else { return }
        Preferences.pinnedFolders.append(url)
    }

    @objc func refresh(_ sender: Any?) {
        IconCache.shared.invalidate(currentURL)
        if isSearching, !searchField.stringValue.isEmpty {
            deepSearch(searchField.stringValue)
        } else {
            reloadDirectory(keepSelection: true, reuse: false)
        }
        sidebar.reload()
    }

    @objc func goBack(_ sender: Any?) {
        if isSearching { endSearch(reload: true); searchField.stringValue = ""; return }
        guard let url = backStack.last else { return }
        let from = pendingURL ?? currentURL
        transition(to: url, select: from.deletingLastPathComponent() == url ? [from] : nil) {
            self.backStack.removeLast()
            self.forwardStack.append(from)
        }
    }

    @objc func goForward(_ sender: Any?) {
        guard let url = forwardStack.last else { return }
        let from = pendingURL ?? currentURL
        transition(to: url, select: nil) {
            self.forwardStack.removeLast()
            self.backStack.append(from)
        }
    }

    @objc func goUp(_ sender: Any?) {
        let base = pendingURL ?? currentURL
        guard base.path != "/" else { return }
        navigate(to: base.deletingLastPathComponent())
    }

    @objc func goToPlace(_ sender: Any?) {
        guard let url = (sender as? NSMenuItem)?.representedObject as? URL else { return }
        navigate(to: url)
    }

    @objc func toggleHidden(_ sender: Any?) { Preferences.showHidden.toggle() }
    @objc func togglePreviewPane(_ sender: Any?) { Preferences.showPreviewPane.toggle() }

    // MARK: Kopieren/Verschieben nach, ZIP

    @objc func copyTo(_ sender: Any?) { transferTo(move: false) }
    @objc func moveTo(_ sender: Any?) { transferTo(move: true) }

    private func transferTo(move: Bool) {
        let urls = fileList.selectedURLs
        guard !urls.isEmpty, let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = currentURL
        panel.prompt = move ? "Verschieben" : "Kopieren"
        panel.message = "\(Format.elements(urls.count)) \(move ? "verschieben" : "kopieren") nach:"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let dir = panel.url, let self else { return }
            FileOps.transfer(urls, into: dir, move: move, window: window) { [weak self] _ in
                self?.reloadDirectory(keepSelection: true)
            }
        }
    }

    @objc func compressSelection(_ sender: Any?) {
        let urls = fileList.selectedURLs
        guard !urls.isEmpty, !isInTrash else { return }
        FileOps.compress(urls, window: view.window) { [weak self] zip in
            guard let self, let zip else { return }
            self.reloadDirectory(select: [zip]) { [weak self] in self?.fileList.beginRename(zip) }
        }
    }

    @objc func extractSelection(_ sender: Any?) {
        guard !isInTrash else { return }
        let zips = fileList.selectedURLs.filter { $0.pathExtension.lowercased() == "zip" }
        for zip in zips {
            FileOps.extract(zip, window: view.window) { [weak self] folder in
                guard let self, let folder else { return }
                self.reloadDirectory(select: [folder])
            }
        }
    }

    @objc func undoFileOperation(_ sender: Any?) {
        guard FileUndoManager.shared.canUndo else { NSSound.beep(); return }
        FileUndoManager.shared.undo()
    }

    @objc func redoFileOperation(_ sender: Any?) {
        guard FileUndoManager.shared.canRedo else { NSSound.beep(); return }
        FileUndoManager.shared.redo()
    }
    @objc func toggleExtensions(_ sender: Any?) { Preferences.showExtensions.toggle() }
    @objc func toggleFolderSizes(_ sender: Any?) { Preferences.computeFolderSizes.toggle() }
    @objc override func toggleSidebar(_ sender: Any?) { Preferences.showSidebar.toggle() }

    @objc func quickLook(_ sender: Any?) { fileList.toggleQuickLook() }

    @objc func focusAddressBar(_ sender: Any?) { addressBar.beginEditing() }

    @objc func focusSearch(_ sender: Any?) {
        view.window?.makeFirstResponder(searchField)
    }

    @objc override func selectAll(_ sender: Any?) {
        fileList.selectAllItems()
    }

    @objc func selectNone(_ sender: Any?) { fileList.setSelection([]) }
    @objc func invertSelection(_ sender: Any?) { fileList.invertSelection() }

    @objc func sortBy(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String, let col = FileColumn(rawValue: raw) else { return }
        // Größe und Datum zuerst absteigend, wie im Explorer.
        let asc = col == fileList.sortKey ? fileList.ascending : !(col == .size || col == .modified || col == .created)
        fileList.setSort(col, ascending: asc)
    }

    /// Ansicht wechseln (Menüband, Menüleiste ⌘1–4, Strg+Umschalt+1/2/3/6, Strg+Mausrad).
    @objc func setViewMode(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String, let mode = ViewMode(rawValue: raw) else { return }
        applyViewMode(mode)
    }

    func applyViewMode(_ mode: ViewMode) {
        Preferences.setViewMode(mode, for: currentURL)
        fileList.setMode(mode)
    }

    @objc func groupBy(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String, let g = Grouping(rawValue: raw) else { return }
        Preferences.setGrouping(g, for: currentURL)
        fileList.setGrouping(g)
    }

    @objc func sortAscending(_ sender: Any?) { fileList.setSort(fileList.sortKey, ascending: true) }
    @objc func sortDescending(_ sender: Any?) { fileList.setSort(fileList.sortKey, ascending: false) }

    // MARK: Menü-Validierung

    /// Betrifft den Knopf neben den Fensterknöpfen; Menüeinträge prüft `validateMenuItem`.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(toggleSidebar(_:)) || super.validateUserInterfaceItem(item)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let count = fileList.selectedItems.count
        switch item.action {
        case #selector(cut(_:)), #selector(copy(_:)), #selector(moveToTrash(_:)), #selector(deletePermanently(_:)),
             #selector(share(_:)), #selector(openSelection(_:)):
            return count > 0
        case #selector(renameSelection(_:)):
            return count == 1 && !isInTrash
        case #selector(copyTo(_:)), #selector(moveTo(_:)):
            return count > 0
        case #selector(compressSelection(_:)):
            return count > 0 && !isInTrash
        case #selector(restoreFromTrash(_:)):
            return canRestore
        case #selector(groupBy(_:)):
            item.state = (item.representedObject as? String) == fileList.grouping.rawValue ? .on : .off
            return !isSearching
        case #selector(extractSelection(_:)):
            return !isInTrash && fileList.selectedURLs.contains { $0.pathExtension.lowercased() == "zip" }
        case #selector(togglePreviewPane(_:)):
            item.state = Preferences.showPreviewPane ? .on : .off
            return true
        case #selector(paste(_:)):
            return FileClipboard.shared.canPaste && !isInTrash && (!isSearching || item.representedObject != nil)
        case #selector(newFolder(_:)), #selector(newTextFile(_:)):
            return !isSearching && !isInTrash
        case #selector(goBack(_:)):
            return !backStack.isEmpty || isSearching
        case #selector(goForward(_:)):
            return !forwardStack.isEmpty
        case #selector(goUp(_:)):
            return currentURL.path != "/"
        case #selector(quickLook(_:)):
            return count > 0
        case #selector(toggleHidden(_:)):
            item.state = Preferences.showHidden ? .on : .off
            return true
        case #selector(toggleExtensions(_:)):
            item.state = Preferences.showExtensions ? .on : .off
            return true
        case #selector(toggleFolderSizes(_:)):
            item.state = Preferences.computeFolderSizes ? .on : .off
            return true
        case #selector(toggleSidebar(_:)):
            item.state = Preferences.showSidebar ? .on : .off
            return true
        case #selector(setViewMode(_:)):
            item.state = (item.representedObject as? String) == fileList.mode.rawValue ? .on : .off
            return true
        case #selector(pinToQuickAccess(_:)):
            return !Preferences.pinnedFolders.contains(targetsForFolderAction)
        default:
            return true
        }
    }
}

/// Dateiliste links, Vorschaufenster rechts.
private final class ContentSplitView: NSSplitView {
    private let limits = Limits()
    /// Nur eigenes Ziehen am Trenner merken, nicht das Ändern der Fenstergröße oder der Seitenleiste.
    fileprivate var isDraggingDivider = false

    init() {
        super.init(frame: .zero)
        isVertical = true
        dividerStyle = .thin
        delegate = limits
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        isDraggingDivider = true
        super.mouseDown(with: event)
        isDraggingDivider = false
    }

    /// Eigenes Objekt: NSSplitView fragt seinen Delegate nach `toggleSidebar:`. Wäre es selbst der Delegate,
    /// liefe das endlos im Kreis.
    private final class Limits: NSObject, NSSplitViewDelegate {
        func splitViewDidResizeSubviews(_ notification: Notification) {
            guard let split = notification.object as? ContentSplitView, split.isDraggingDivider,
                  let preview = split.arrangedSubviews.last, !preview.isHidden else { return }
            UserDefaults.standard.set(Double(preview.frame.width), forKey: "previewWidth")
        }

        func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
            max(splitView.bounds.width - 700, 300)
        }

        func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
            splitView.bounds.width - 200
        }
    }
}
