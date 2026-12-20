import AppKit

/// Knoten im Navigationsbereich.
final class SidebarNode {
    let title: String
    let url: URL?
    let isHeader: Bool
    let expandable: Bool
    let isPinned: Bool
    private var loadedChildren: [SidebarNode]?
    private let fixedChildren: (() -> [SidebarNode])?

    init(header: String, children: @escaping () -> [SidebarNode]) {
        title = header; url = nil; isHeader = true; expandable = true; isPinned = false
        fixedChildren = children
    }

    init(url: URL, title: String? = nil, expandable: Bool, pinned: Bool = false) {
        self.url = url
        self.title = title ?? Format.displayName(url)
        isHeader = false
        self.expandable = expandable
        isPinned = pinned
        fixedChildren = nil
    }

    var children: [SidebarNode] {
        if let loadedChildren { return loadedChildren }
        let result: [SidebarNode]
        if let fixedChildren {
            result = fixedChildren()
        } else if let url, expandable {
            result = Self.subfolders(of: url).map { SidebarNode(url: $0, expandable: true) }
        } else {
            result = []
        }
        loadedChildren = result
        return result
    }

    func invalidate() { loadedChildren = nil }

    static func subfolders(of url: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys,
            options: Preferences.showHidden ? [] : [.skipsHiddenFiles])) ?? []
        return urls.filter {
            let v = try? $0.resourceValues(forKeys: Set(keys))
            return v?.isDirectory == true && v?.isPackage != true
        }.sorted { Format.displayName($0).localizedStandardCompare(Format.displayName($1)) == .orderedAscending }
    }

    var icon: NSImage? {
        guard let url else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let symbol: String?
        switch url.path {
        case home.path: symbol = "house"
        case home.appendingPathComponent("Desktop").path: symbol = "menubar.dock.rectangle"
        case home.appendingPathComponent("Documents").path: symbol = "doc"
        case home.appendingPathComponent("Downloads").path: symbol = "arrow.down.circle"
        case home.appendingPathComponent("Pictures").path: symbol = "photo"
        case home.appendingPathComponent("Music").path: symbol = "music.note"
        case home.appendingPathComponent("Movies").path: symbol = "film"
        case "/Applications": symbol = "square.grid.3x3"
        default: symbol = nil
        }
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title) { return img }
        return IconCache.shared.icon(for: url)
    }
}

/// Navigationsbereich links: Schnellzugriff + Ordnerbaum.
final class SidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    weak var browser: BrowserViewController?
    let outline = SidebarOutlineView()
    private var roots: [SidebarNode] = []
    private var suppressNavigation = false

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let col = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .default
        outline.floatsGroupRows = false
        outline.indentationPerLevel = 12
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked(_:))
        outline.sidebar = self
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([.copy, .move], forLocal: false)

        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu

        scroll.documentView = outline
        let effect = NSVisualEffectView()
        effect.material = .sidebar
        effect.blendingMode = .behindWindow
        scroll.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: effect.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        view = effect
        buildRoots()
    }

    func buildRoots() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let quick = SidebarNode(header: "Schnellzugriff") {
            var nodes = [
                SidebarNode(url: home.appendingPathComponent("Desktop"), title: "Schreibtisch", expandable: false),
                SidebarNode(url: home.appendingPathComponent("Downloads"), title: "Downloads", expandable: false),
                SidebarNode(url: home.appendingPathComponent("Documents"), title: "Dokumente", expandable: false),
                SidebarNode(url: home.appendingPathComponent("Pictures"), title: "Bilder", expandable: false),
                SidebarNode(url: home.appendingPathComponent("Music"), title: "Musik", expandable: false),
                SidebarNode(url: home.appendingPathComponent("Movies"), title: "Filme", expandable: false),
                SidebarNode(url: URL(fileURLWithPath: "/Applications"), title: "Programme", expandable: false),
            ].filter { FileManager.default.fileExists(atPath: $0.url!.path) }
            nodes += Preferences.pinnedFolders.map { SidebarNode(url: $0, expandable: false, pinned: true) }
            return nodes
        }
        let mac = SidebarNode(header: "Dieser Mac") {
            var nodes = [SidebarNode(url: home, expandable: true)]
            let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey],
                                                                options: [.skipHiddenVolumes]) ?? []
            nodes += volumes.map { SidebarNode(url: $0, expandable: true) }
            return nodes
        }
        roots = [quick, mac]
        outline.reloadData()
        roots.forEach { outline.expandItem($0) }
    }

    /// Baum neu laden (z. B. nach Umschalten der ausgeblendeten Elemente), aufgeklappte Ordner bleiben offen.
    func reload() {
        let expanded = expandedURLs()
        buildRoots()
        for url in expanded.sorted(by: { $0.path.count < $1.path.count }) {
            if let node = findLoadedNode(url) { outline.expandItem(node) }
        }
        if let current = browser?.currentURL { reveal(current) }
    }

    private func expandedURLs() -> [URL] {
        (0..<outline.numberOfRows).compactMap { row in
            guard let node = outline.item(atRow: row) as? SidebarNode, !node.isHeader,
                  outline.isItemExpanded(node) else { return nil }
            return node.url
        }
    }

    private func findLoadedNode(_ url: URL) -> SidebarNode? {
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarNode, node.url?.standardizedFileURL == url.standardizedFileURL {
                return node
            }
        }
        return nil
    }

    /// Markiert den aktuellen Ordner im Baum und klappt den Pfad dorthin auf (wie im Explorer).
    func reveal(_ url: URL) {
        let target = url.standardizedFileURL
        suppressNavigation = true
        defer { suppressNavigation = false }

        // 1. Genauer Treffer im Schnellzugriff
        if let quick = roots.first, let hit = quick.children.first(where: { $0.url?.standardizedFileURL == target }) {
            select(hit); return
        }
        // 2. Im Baum unter "Dieser Mac" den längsten passenden Wurzelpfad suchen und aufklappen
        guard let mac = roots.last else { return }
        let candidates = mac.children.filter { node in
            guard let p = node.url?.standardizedFileURL.path else { return false }
            return target.path == p || target.path.hasPrefix(p == "/" ? "/" : p + "/")
        }
        guard var node = candidates.max(by: { ($0.url?.path.count ?? 0) < ($1.url?.path.count ?? 0) }) else {
            outline.deselectAll(nil); return
        }
        while node.url?.standardizedFileURL != target {
            outline.expandItem(node)
            guard let next = node.children.first(where: { child in
                guard let p = child.url?.standardizedFileURL.path else { return false }
                return target.path == p || target.path.hasPrefix(p + "/")
            }) else { break }
            node = next
        }
        select(node)
    }

    private func select(_ node: SidebarNode) {
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    @objc private func clicked(_ sender: Any?) {
        let row = outline.clickedRow
        guard row >= 0, let node = outline.item(atRow: row) as? SidebarNode, let url = node.url else { return }
        let mods = NSApp.currentEvent?.modifierFlags ?? []
        if mods.contains(.command) {
            browser?.openTab(url)
            if let current = browser?.currentURL { reveal(current) }
        } else {
            browser?.navigate(to: url)
        }
    }

    /// Mit den Pfeiltasten durch den Baum: Ordner wird direkt geöffnet (wie im Explorer).
    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !suppressNavigation, NSApp.currentEvent?.type == .keyDown,
              let node = outline.item(atRow: outline.selectedRow) as? SidebarNode, let url = node.url else { return }
        browser?.navigate(to: url)
    }

    func middleClicked(row: Int) {
        guard let node = outline.item(atRow: row) as? SidebarNode, let url = node.url else { return }
        browser?.openTab(url)
    }

    // MARK: Data Source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? SidebarNode else { return roots.count }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? SidebarNode else { return roots[index] }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? SidebarNode)?.expandable ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? SidebarNode)?.isHeader ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !((item as? SidebarNode)?.isHeader ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        if node.isHeader {
            let id = NSUserInterfaceItemIdentifier("HeaderCell")
            let cell = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
                let c = NSTableCellView()
                c.identifier = id
                let t = NSTextField(labelWithString: "")
                t.translatesAutoresizingMaskIntoConstraints = false
                c.addSubview(t)
                c.textField = t
                NSLayoutConstraint.activate([
                    t.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                    t.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                ])
                return c
            }()
            cell.textField?.stringValue = node.title
            return cell
        }
        let id = NSUserInterfaceItemIdentifier("FolderCell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = id
            let img = NSImageView()
            let t = NSTextField(labelWithString: "")
            t.lineBreakMode = .byTruncatingTail
            [img, t].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; c.addSubview($0) }
            c.imageView = img
            c.textField = t
            NSLayoutConstraint.activate([
                img.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                img.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                img.widthAnchor.constraint(equalToConstant: 16),
                img.heightAnchor.constraint(equalToConstant: 16),
                t.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 6),
                t.trailingAnchor.constraint(lessThanOrEqualTo: c.trailingAnchor, constant: -2),
                t.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        cell.textField?.stringValue = node.title
        cell.imageView?.image = node.icon
        cell.imageView?.contentTintColor = .controlAccentColor
        cell.toolTip = node.url?.path
        return cell
    }

    // MARK: Drag & Drop auf Ordner im Baum

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? SidebarNode, let url = node.url else { return nil }
        return url as NSURL
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard let node = item as? SidebarNode, node.url != nil, index == NSOutlineViewDropOnItemIndex else { return [] }
        return DropHelper.operation(for: info, into: node.url!)
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        guard let node = item as? SidebarNode, let target = node.url else { return false }
        return browser?.performDrop(info, into: target) ?? false
    }

    // MARK: Kontextmenü

    private var menuNode: SidebarNode?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outline.clickedRow
        guard row >= 0, let node = outline.item(atRow: row) as? SidebarNode, let url = node.url else { return }
        menuNode = node
        func add(_ title: String, _ action: Selector) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            menu.addItem(i)
        }
        add("Öffnen", #selector(menuOpen(_:)))
        add("In neuem Tab öffnen", #selector(menuOpenTab(_:)))
        menu.addItem(.separator())
        if node.isPinned {
            add("Vom Schnellzugriff lösen", #selector(menuUnpin(_:)))
        } else if !Preferences.pinnedFolders.contains(url) {
            add("An Schnellzugriff anheften", #selector(menuPin(_:)))
        }
        add("Im Terminal öffnen", #selector(menuTerminal(_:)))
        add("Als Pfad kopieren", #selector(menuCopyPath(_:)))
        add("Im Finder zeigen", #selector(menuFinder(_:)))
    }

    @objc private func menuOpen(_ s: Any?) { if let u = menuNode?.url { browser?.navigate(to: u) } }
    @objc private func menuOpenTab(_ s: Any?) { if let u = menuNode?.url { browser?.openTab(u) } }
    @objc private func menuPin(_ s: Any?) { if let u = menuNode?.url { Preferences.pinnedFolders.append(u) } }
    @objc private func menuUnpin(_ s: Any?) {
        if let u = menuNode?.url { Preferences.pinnedFolders.removeAll { $0.path == u.path } }
    }
    @objc private func menuTerminal(_ s: Any?) { if let u = menuNode?.url { Actions.openInTerminal(u) } }
    @objc private func menuCopyPath(_ s: Any?) { if let u = menuNode?.url { Actions.copyPaths([u]) } }
    @objc private func menuFinder(_ s: Any?) { if let u = menuNode?.url { Actions.revealInFinder([u]) } }

    var isNavigationSuppressed: Bool { suppressNavigation }
}

final class SidebarOutlineView: NSOutlineView {
    weak var sidebar: SidebarController?

    override func otherMouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if event.buttonNumber == 2, row >= 0 { sidebar?.middleClicked(row: row) } else { super.otherMouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        // Enter öffnet den markierten Ordner, F5 aktualisiert.
        if event.keyCode == 36 || event.keyCode == 76,
           let node = item(atRow: selectedRow) as? SidebarNode, let url = node.url {
            sidebar?.browser?.navigate(to: url)
            return
        }
        if event.keyCode == 96 { sidebar?.reload(); return }
        super.keyDown(with: event)
    }
}
