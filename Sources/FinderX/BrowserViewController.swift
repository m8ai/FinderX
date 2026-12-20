import AppKit
import Quartz

/// Ein Tab: Navigationszeile, Menüband, Ordnerbaum, Dateiliste, Statusleiste.
final class BrowserViewController: NSViewController, NSMenuItemValidation, NSSearchFieldDelegate, NSSplitViewDelegate {
    private(set) var currentURL: URL
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    var titleDidChange: ((String, URL?) -> Void)?

    private let addressBar = AddressBar()
    private lazy var commandBar = CommandBar(browser: self)
    private let sidebar = SidebarController()
    let fileList = FileListController()
    private let statusBar = StatusBar()
    private let searchField = NSSearchField()
    private let splitView = NSSplitView()
    private var backButton: NSButton!
    private var forwardButton: NSButton!
    private var upButton: NSButton!

    private let watcher = DirectoryWatcher()
    private var searchToken: CancelToken?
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
        searchField.widthAnchor.constraint(equalToConstant: 240).isActive = true
        searchField.controlSize = .large

        let navRow = NSStackView(views: [backButton, forwardButton, upButton, refreshButton, addressBar, searchField])
        navRow.orientation = .horizontal
        navRow.spacing = 4
        navRow.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 4, right: 10)
        navRow.setCustomSpacing(10, after: refreshButton)
        navRow.setCustomSpacing(10, after: addressBar)

        let topSeparator = separator()
        let bottomSeparator = separator()

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        addChild(sidebar)
        addChild(fileList)
        sidebar.browser = self
        fileList.browser = self
        splitView.addArrangedSubview(sidebar.view)
        splitView.addArrangedSubview(fileList.view)
        splitView.setHoldingPriority(.init(260), forSubviewAt: 0)
        splitView.setHoldingPriority(.init(250), forSubviewAt: 1)
        sidebar.view.isHidden = !Preferences.showSidebar

        for v in [navRow, commandBar, topSeparator, splitView, bottomSeparator, statusBar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            navRow.topAnchor.constraint(equalTo: root.topAnchor),
            navRow.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            navRow.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            commandBar.topAnchor.constraint(equalTo: navRow.bottomAnchor),
            commandBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            commandBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topSeparator.topAnchor.constraint(equalTo: commandBar.bottomAnchor),
            topSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            splitView.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
            splitView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomSeparator.topAnchor.constraint(equalTo: splitView.bottomAnchor),
            bottomSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.topAnchor.constraint(equalTo: bottomSeparator.bottomAnchor),
            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if !loadDirectory(currentURL) {
            currentURL = FileManager.default.homeDirectoryForCurrentUser
            _ = loadDirectory(currentURL)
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
        let width = UserDefaults.standard.double(forKey: "sidebarWidth")
        DispatchQueue.main.async { [weak self] in
            self?.splitView.setPosition(width >= 140 ? width : 230, ofDividerAt: 0)
        }
        fileList.focus()
        sidebar.reveal(currentURL)
    }

    func tearDown() {
        watcher.stop()
        searchToken?.cancel()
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

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard didInitialLayout, let side = splitView.arrangedSubviews.first, !side.isHidden,
              NSApp.currentEvent?.type == .leftMouseDragged else { return }
        UserDefaults.standard.set(Double(side.frame.width), forKey: "sidebarWidth")
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        140
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        min(500, splitView.bounds.width - 300)
    }

    // MARK: Navigation

    func navigate(to url: URL, recordHistory: Bool = true) {
        var target = url.standardizedFileURL
        if let resolved = try? URL(resolvingAliasFileAt: target), resolved != target { target = resolved.standardizedFileURL }
        if isSearching { endSearch(reload: false) }
        let previous = currentURL
        guard target != currentURL || !recordHistory else {
            reloadDirectory(keepSelection: true); return
        }
        // Beim Hochgehen den Ordner markieren, aus dem man kommt (wie im Explorer).
        let selectPrevious = previous.deletingLastPathComponent().standardizedFileURL == target ? [previous] : nil
        guard loadDirectory(target, select: selectPrevious) else { return }
        if recordHistory {
            backStack.append(previous)
            forwardStack.removeAll()
        }
    }

    /// Lädt einen Ordner. Gibt false zurück, wenn er nicht gelesen werden kann.
    @discardableResult
    private func loadDirectory(_ url: URL, select: [URL]? = nil, keepSelection: Bool = false) -> Bool {
        let items: [FileItem]
        do {
            items = try FileItem.load(directory: url, showHidden: Preferences.showHidden)
        } catch {
            showAccessError(url, error)
            return false
        }
        if url != currentURL {
            FolderSizeCalculator.shared.cancelAll()
            searchField.stringValue = ""
            fileList.filter = ""
        }
        currentURL = url
        fileList.setMode(Preferences.viewMode(for: url))
        fileList.setItems(items, select: select, keepSelection: keepSelection)
        addressBar.setURL(url)
        searchField.placeholderString = "Durchsuchen: \(Format.displayName(url))"
        updateTitle()
        updateNavButtons()
        if isViewLoaded, view.window != nil { sidebar.reveal(url) }
        watcher.watch(url) { [weak self] in self?.directoryChangedOnDisk() }
        selectionChanged()
        return true
    }

    func reloadDirectory(select: [URL]? = nil, keepSelection: Bool = false) {
        guard !isSearching else { return }
        if !FileManager.default.fileExists(atPath: currentURL.path) {
            // Ordner wurde gelöscht oder umbenannt: zum nächsten existierenden Elternordner.
            var u = currentURL.deletingLastPathComponent()
            while !FileManager.default.fileExists(atPath: u.path) && u.path != "/" { u = u.deletingLastPathComponent() }
            navigate(to: u, recordHistory: false)
            return
        }
        loadDirectory(currentURL, select: select, keepSelection: select == nil ? keepSelection : false)
    }

    private func directoryChangedOnDisk() {
        guard !fileList.isRenaming else { return }
        reloadDirectory(keepSelection: true)
    }

    private func showAccessError(_ url: URL, _ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Auf „\(Format.displayName(url))“ kann nicht zugegriffen werden."
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError {
            alert.informativeText = "Zugriff verweigert. Für geschützte Ordner braucht FinderX ggf. „Festplattenvollzugriff“ unter Systemeinstellungen › Datenschutz & Sicherheit."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Einstellungen öffnen")
            if alert.runModal() == .alertSecondButtonReturn,
               let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(u)
            }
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
        upButton?.isEnabled = currentURL.path != "/"
    }

    private func preferencesChanged() {
        if sidebar.view.isHidden == Preferences.showSidebar {
            sidebar.view.isHidden = !Preferences.showSidebar
            splitView.adjustSubviews()
            if Preferences.showSidebar {
                let width = UserDefaults.standard.double(forKey: "sidebarWidth")
                splitView.setPosition(width >= 140 ? width : 230, ofDividerAt: 0)
            }
        }
        sidebar.reload()
        if !Preferences.computeFolderSizes { FolderSizeCalculator.shared.cancelAll() }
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
    }

    private func updateCommandState() {
        commandBar.update(selectionCount: fileList.selectedItems.count,
                          canPaste: FileClipboard.shared.canPaste && !isSearching)
    }

    var currentSort: (String, Bool) { (fileList.sortKey.rawValue, fileList.ascending) }

    /// Zielordner für Drops in die freie Fläche (nicht bei Suchergebnissen).
    var dropDirectory: URL? { isSearching ? nil : currentURL }

    func performDrop(_ info: NSDraggingInfo, into dir: URL) -> Bool {
        let op = DropHelper.operation(for: info, into: dir)
        guard !op.isEmpty else { return false }
        let sources = DropHelper.urls(from: info)
        FileOps.transfer(sources, into: dir, move: op == .move, window: view.window,
                         progress: { [weak self] in self?.statusBar.setActivity($0) },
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
        searchToken?.cancel()
        let token = CancelToken()
        searchToken = token
        isSearching = true
        fileList.filter = ""
        fileList.isSearchResults = true
        FolderSizeCalculator.shared.cancelAll()
        fileList.setItems([])
        addressBar.setSearchTitle("Suchergebnisse für „\(query)“ in \(Format.displayName(currentURL))")
        statusBar.setActivity("Suche …")
        updateTitle()
        updateCommandState()

        let root = currentURL
        let showHidden = Preferences.showHidden
        let limit = 5000
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let options: FileManager.DirectoryEnumerationOptions = showHidden ? [.skipsPackageDescendants]
                : [.skipsHiddenFiles, .skipsPackageDescendants]
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: FileItem.resourceKeys,
                                                         options: options, errorHandler: { _, _ in true }) else { return }
            var batch: [FileItem] = []
            var count = 0
            var lastFlush = Date()
            func flush() {
                let b = batch
                batch = []
                lastFlush = Date()
                DispatchQueue.main.async {
                    guard !token.isCancelled, let self else { return }
                    self.fileList.appendItems(b)
                }
            }
            for case let url as URL in e {
                if token.isCancelled { return }
                if url.lastPathComponent.localizedCaseInsensitiveContains(query) {
                    batch.append(FileItem(url: url))
                    count += 1
                    if count >= limit { break }
                }
                if !batch.isEmpty && Date().timeIntervalSince(lastFlush) > 0.3 { flush() }
            }
            flush()
            DispatchQueue.main.async {
                guard !token.isCancelled, let self else { return }
                self.statusBar.setActivity(count >= limit ? "Suche beendet (auf \(limit) Treffer begrenzt)" : "Suche beendet")
            }
        }
    }

    private func endSearch(reload: Bool) {
        searchToken?.cancel()
        searchToken = nil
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
        navigate(to: target.deletingLastPathComponent())
        fileList.select([target])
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
        guard !isSearching || (sender as? NSMenuItem)?.representedObject != nil else { NSSound.beep(); return }
        let clip = FileClipboard.shared
        let sources = clip.urls
        guard !sources.isEmpty else { NSSound.beep(); return }
        let move = clip.isCut
        FileOps.transfer(sources, into: target, move: move, window: view.window,
                         progress: { [weak self] in self?.statusBar.setActivity($0) },
                         completion: { [weak self] done in
                             if move { clip.finishCut() }
                             guard let self else { return }
                             if target.pathKey == self.currentURL.pathKey { self.reloadDirectory(select: done) }
                             else { self.reloadDirectory(keepSelection: true) }
                         })
    }

    @objc func renameSelection(_ sender: Any?) {
        guard fileList.selectedItems.count == 1, let url = fileList.selectedURLs.first else { return }
        fileList.beginRename(url)
    }

    @objc func moveToTrash(_ sender: Any?) {
        let urls = fileList.selectedURLs
        guard !urls.isEmpty else { return }
        FileOps.trash(urls, window: view.window)
        if isSearching {
            let removed = Set(urls)
            fileList.setItems(fileList.items.filter { !removed.contains($0.url) })
        } else {
            reloadDirectory(keepSelection: true)
        }
    }

    @objc func deletePermanently(_ sender: Any?) {
        let urls = fileList.selectedURLs
        guard !urls.isEmpty else { return }
        FileOps.deletePermanently(urls, window: view.window) { [weak self] in
            self?.reloadDirectory(keepSelection: true)
        }
    }

    @objc func newFolder(_ sender: Any?) {
        guard !isSearching, let url = FileOps.newFolder(in: currentURL, window: view.window) else { return }
        reloadDirectory(select: [url])
        fileList.beginRename(url)
    }

    @objc func newTextFile(_ sender: Any?) {
        guard !isSearching, let url = FileOps.newTextFile(in: currentURL, window: view.window) else { return }
        reloadDirectory(select: [url])
        fileList.beginRename(url)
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
        statusBar.setActivity("Pfad kopiert")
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
            reloadDirectory(keepSelection: true)
        }
        sidebar.reload()
    }

    @objc func goBack(_ sender: Any?) {
        if isSearching { endSearch(reload: true); searchField.stringValue = ""; return }
        guard let url = backStack.popLast() else { return }
        let from = currentURL
        if loadDirectory(url, select: from.deletingLastPathComponent() == url ? [from] : nil) {
            forwardStack.append(from)
        } else {
            backStack.append(url)
        }
        updateNavButtons()
    }

    @objc func goForward(_ sender: Any?) {
        guard let url = forwardStack.popLast() else { return }
        let from = currentURL
        if loadDirectory(url) { backStack.append(from) } else { forwardStack.append(url) }
        updateNavButtons()
    }

    @objc func goUp(_ sender: Any?) {
        guard currentURL.path != "/" else { return }
        navigate(to: currentURL.deletingLastPathComponent())
    }

    @objc func goToPlace(_ sender: Any?) {
        guard let url = (sender as? NSMenuItem)?.representedObject as? URL else { return }
        navigate(to: url)
    }

    @objc func toggleHidden(_ sender: Any?) { Preferences.showHidden.toggle() }
    @objc func toggleFolderSizes(_ sender: Any?) { Preferences.computeFolderSizes.toggle() }
    @objc func toggleSidebar(_ sender: Any?) { Preferences.showSidebar.toggle() }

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
        let asc = col == fileList.sortKey ? fileList.ascending : !(col == .size || col == .modified)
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

    @objc func sortAscending(_ sender: Any?) { fileList.setSort(fileList.sortKey, ascending: true) }
    @objc func sortDescending(_ sender: Any?) { fileList.setSort(fileList.sortKey, ascending: false) }

    // MARK: Menü-Validierung

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let count = fileList.selectedItems.count
        switch item.action {
        case #selector(cut(_:)), #selector(copy(_:)), #selector(moveToTrash(_:)), #selector(deletePermanently(_:)),
             #selector(share(_:)), #selector(openSelection(_:)):
            return count > 0
        case #selector(renameSelection(_:)):
            return count == 1
        case #selector(paste(_:)):
            return FileClipboard.shared.canPaste && (!isSearching || item.representedObject != nil)
        case #selector(newFolder(_:)), #selector(newTextFile(_:)):
            return !isSearching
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
