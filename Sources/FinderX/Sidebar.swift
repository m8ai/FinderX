import AppKit

/// Knoten im Navigationsbereich.
final class SidebarNode {
    let title: String
    let url: URL?
    let isHeader: Bool
    let expandable: Bool
    let isPinned: Bool
    /// Eigener Startpunkt für den Pfad darunter, weil der Baum unter "Dieser Mac" ihn nicht unbedingt zeigt.
    let isAnchor: Bool
    var isVolume = false
    private var loadedChildren: [SidebarNode]?
    private let fixedChildren: (() -> [SidebarNode])?

    init(header: String, children: @escaping () -> [SidebarNode]) {
        title = header; url = nil; isHeader = true; expandable = true; isPinned = false; isAnchor = false
        fixedChildren = children
    }

    init(url: URL, title: String? = nil, expandable: Bool, pinned: Bool = false, anchor: Bool = false) {
        self.url = url
        self.title = title ?? Format.displayName(url)
        isHeader = false
        self.expandable = expandable
        isPinned = pinned
        isAnchor = pinned || anchor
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

    /// Vergleichspfad. URLs selbst taugen nicht dafür: Sie unterscheiden sich schon durch einen Schrägstrich am Ende.
    lazy var path: String? = url.map(Self.path)
    static func path(_ url: URL) -> String { url.standardizedFileURL.path }

    /// Liegt der Pfad in diesem Ordner (oder ist er es selbst)?
    func contains(_ target: String) -> Bool {
        guard let path else { return false }
        return target == path || target.hasPrefix(path == "/" ? "/" : path + "/")
    }

    static func subfolders(of url: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys,
            options: Preferences.showHidden ? [] : [.skipsHiddenFiles])) ?? []
        let keySet = Set(keys)
        return urls.filter {
            let v = try? $0.resourceValues(forKeys: keySet)
            return v?.isDirectory == true && v?.isPackage != true
        }
        .map { (url: $0, name: Format.displayName($0)) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        .map(\.url)
    }

    static let iCloudDrive = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")

    /// Einfarbiges Symbol wie in der Seitenleiste des Finders.
    var symbol: String {
        guard let url else { return "folder" }
        let home = FileManager.default.homeDirectoryForCurrentUser
        if isVolume { return url.path == "/" ? "internaldrive" : "externaldrive" }
        switch url.path {
        case home.path: return "house"
        case home.appendingPathComponent("Desktop").path: return "menubar.dock.rectangle"
        case home.appendingPathComponent("Documents").path: return "doc"
        case home.appendingPathComponent("Downloads").path: return "arrow.down.circle"
        case home.appendingPathComponent("Pictures").path: return "photo"
        case home.appendingPathComponent("Music").path: return "music.note"
        case home.appendingPathComponent("Movies").path: return "film"
        case "/Applications": return "square.grid.2x2"
        case Trash.home.path: return "trash"
        case Self.iCloudDrive.path: return "icloud"
        default: return "folder"
        }
    }

    var icon: NSImage? { NSImage(systemSymbolName: symbol, accessibilityDescription: title) }
}

/// Navigationsbereich links: Favoriten, angeheftete Ordner und Ordnerbaum.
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
        outline.rowSizeStyle = .custom // feste Maße, siehe SidebarStyle
        outline.floatsGroupRows = false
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
        view = scroll // Hintergrund und Abstand zu den Fensterknöpfen kommen vom NSSplitViewItem der Seitenleiste
        buildRoots()
        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            wnc.addObserver(self, selector: #selector(volumesChanged(_:)), name: name, object: nil)
        }
    }

    @objc private func volumesChanged(_ note: Notification) {
        reload()
        browser?.reloadDirectory(keepSelection: true) // falls der aktuelle Ordner auf dem Laufwerk lag
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func buildRoots() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let favorites = SidebarNode(header: "Favoriten") {
            [
                SidebarNode(url: home, expandable: false),
                SidebarNode(url: home.appendingPathComponent("Desktop"), title: "Schreibtisch", expandable: false),
                SidebarNode(url: home.appendingPathComponent("Documents"), title: "Dokumente", expandable: false),
                SidebarNode(url: home.appendingPathComponent("Downloads"), title: "Downloads", expandable: false),
                SidebarNode(url: URL(fileURLWithPath: "/Applications"), title: "Programme", expandable: false),
                SidebarNode(url: SidebarNode.iCloudDrive, title: "iCloud Drive", expandable: true, anchor: true),
                SidebarNode(url: home.appendingPathComponent("Pictures"), title: "Bilder", expandable: false),
                SidebarNode(url: home.appendingPathComponent("Music"), title: "Musik", expandable: false),
                SidebarNode(url: home.appendingPathComponent("Movies"), title: "Filme", expandable: false),
            ].filter { FileManager.default.fileExists(atPath: $0.url!.path) }
                + [SidebarNode(url: Trash.home, title: "Papierkorb", expandable: false)]
        }
        let pinned = Preferences.pinnedFolders.map { SidebarNode(url: $0, expandable: true, pinned: true) }
        let mac = SidebarNode(header: "Dieser Mac") {
            var nodes = [SidebarNode(url: home, expandable: true)]
            let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey],
                                                                options: [.skipHiddenVolumes]) ?? []
            nodes += volumes.map { url in
                let node = SidebarNode(url: url, expandable: true)
                node.isVolume = true
                return node
            }
            return nodes
        }
        roots = [favorites] + (pinned.isEmpty ? [] : [SidebarNode(header: "Angeheftet") { pinned }]) + [mac]
        outline.reloadData()
        roots.forEach { outline.expandItem($0) }
    }

    /// Baum neu laden (z. B. nach Umschalten der ausgeblendeten Elemente), aufgeklappte Ordner bleiben offen.
    func reload() {
        let rows = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? SidebarNode }
        let expanded = rows.filter { !$0.isHeader && outline.isItemExpanded($0) }.map(place)
        let selected = selectedNode.map(place)
        let inAnchor = isInAnchor(selectedNode)
        buildRoots()
        for p in expanded { if let node = node(at: p) { outline.expandItem(node) } }
        if let selected, let node = node(at: selected) { select(node) }
        if let current = browser?.currentURL { reveal(current, preferAnchor: inAnchor) }
    }

    private var selectedNode: SidebarNode? {
        outline.selectedRow >= 0 ? outline.item(atRow: outline.selectedRow) as? SidebarNode : nil
    }

    /// Stelle eines Knotens: Bereich und Pfade bis zu ihm. Derselbe Ordner kann oben und im Baum stehen.
    private func place(_ node: SidebarNode) -> [String] {
        var result: [String] = [], n: SidebarNode? = node
        while let x = n {
            result.insert(x.path ?? x.title, at: 0)
            n = outline.parent(forItem: x) as? SidebarNode
        }
        return result
    }

    private func node(at place: [String]) -> SidebarNode? {
        var level = roots, found: SidebarNode?
        for (i, step) in place.enumerated() {
            guard let n = level.first(where: { ($0.path ?? $0.title) == step }) else { return nil }
            found = n
            if i < place.count - 1 { level = n.children }
        }
        return found
    }

    private func isInAnchor(_ node: SidebarNode?) -> Bool {
        var n = node
        while let x = n {
            if x.isAnchor { return true }
            n = outline.parent(forItem: x) as? SidebarNode
        }
        return false
    }

    /// Markiert den aktuellen Ordner und klappt den Pfad dorthin auf (wie im Explorer).
    /// `preferAnchor`: unter einem angehefteten Ordner (oder iCloud Drive) bleiben, auch wenn der Baum das Ziel ebenfalls zeigen kann.
    func reveal(_ url: URL, preferAnchor: Bool = false) {
        let target = SidebarNode.path(url)
        let current = selectedNode
        suppressNavigation = true
        defer { suppressNavigation = false }

        // 1. Schon markiert, z. B. gerade angeklickt: nicht an eine andere Stelle springen
        if let current, current.path == target { select(current); return }
        // 2. Genauer Treffer in den oberen Abschnitten
        let quick = roots.dropLast().flatMap(\.children)
        if let hit = quick.first(where: { $0.path == target }) { select(hit); return }
        // 3. Unter einem angehefteten Ordner, wenn man von dort kommt oder der Baum nicht bis zum Ziel reicht.
        //    OneDrive und andere Cloud-Ordner liegen im ausgeblendeten Ordner "Library", den der Baum nicht zeigt.
        let anchored = chain(to: target, from: quick.filter(\.isAnchor))
        if !anchored.isEmpty, preferAnchor || isInAnchor(current) { show(anchored); return }
        // 4. Im Baum unter "Dieser Mac"
        let tree = chain(to: target, from: roots.last?.children ?? [])
        show(tree.last?.path != target && !anchored.isEmpty ? anchored : tree)
    }

    /// Knoten vom passendsten Startordner so weit Richtung Ziel, wie der Baum reicht.
    private func chain(to target: String, from starts: [SidebarNode]) -> [SidebarNode] {
        guard var node = starts.filter({ $0.contains(target) }).max(by: { $0.path!.count < $1.path!.count }) else { return [] }
        var result = [node]
        while node.path != target, let next = node.children.first(where: { $0.contains(target) }) {
            result.append(next)
            node = next
        }
        return result
    }

    private func show(_ chain: [SidebarNode]) {
        guard let last = chain.last else { outline.deselectAll(nil); return }
        chain.dropLast().forEach { outline.expandItem($0) }
        select(last)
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
        if node.isVolume, let url = node.url { return volumeCell(node, url: url) }
        let id = NSUserInterfaceItemIdentifier("FolderCell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? SidebarCellView ?? {
            let c = SidebarCellView()
            c.identifier = id
            let img = NSImageView()
            let t = NSTextField(labelWithString: "")
            SidebarStyle.arrange(img, t, in: c)
            t.trailingAnchor.constraint(lessThanOrEqualTo: c.trailingAnchor).isActive = true
            c.imageView = img
            c.name = t
            return c
        }()
        cell.name?.stringValue = node.title
        cell.imageView?.image = node.icon
        cell.toolTip = node.url?.path
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard (item as? SidebarNode)?.isHeader == true else { return SidebarStyle.rowHeight }
        return SidebarStyle.headerHeight
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { SidebarRowView() }

    // MARK: Drag & Drop auf Ordner im Baum

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? SidebarNode, let url = node.url, !Trash.isRoot(url) else { return nil }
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
        if Trash.isRoot(url) { add("Papierkorb leeren …", #selector(menuEmptyTrash(_:))); return }
        if node.isPinned {
            add("Von Seitenleiste lösen", #selector(menuUnpin(_:)))
        } else if !Preferences.pinnedFolders.contains(url) {
            add("An Seitenleiste anheften", #selector(menuPin(_:)))
        }
        add("Im Terminal öffnen", #selector(menuTerminal(_:)))
        add("Als Pfad kopieren", #selector(menuCopyPath(_:)))
        add("Im Finder zeigen", #selector(menuFinder(_:)))
        if node.isVolume, VolumeInfo(url).isEjectable {
            menu.addItem(.separator())
            add("Auswerfen", #selector(menuEject(_:)))
        }
    }

    @objc private func menuOpen(_ s: Any?) { if let u = menuNode?.url { browser?.navigate(to: u) } }
    @objc private func menuOpenTab(_ s: Any?) { if let u = menuNode?.url { browser?.openTab(u) } }
    @objc private func menuEmptyTrash(_ s: Any?) { browser?.emptyTrash(s) }
    @objc private func menuPin(_ s: Any?) { if let u = menuNode?.url { Preferences.pinnedFolders.append(u) } }
    @objc private func menuUnpin(_ s: Any?) {
        if let u = menuNode?.url { Preferences.pinnedFolders.removeAll { $0.path == u.path } }
    }
    @objc private func menuTerminal(_ s: Any?) { if let u = menuNode?.url { Actions.openInTerminal(u) } }
    @objc private func menuCopyPath(_ s: Any?) { if let u = menuNode?.url { Actions.copyPaths([u]) } }
    @objc private func menuFinder(_ s: Any?) { if let u = menuNode?.url { Actions.revealInFinder([u]) } }
    @objc private func menuEject(_ s: Any?) { if let u = menuNode?.url { Self.eject(u, window: view.window) } }

    // MARK: Laufwerke

    /// Zeile für ein Laufwerk: Name, freier Speicher und ggf. Auswerfen-Knopf.
    private func volumeCell(_ node: SidebarNode, url: URL) -> NSView {
        let id = NSUserInterfaceItemIdentifier("VolumeCell")
        let cell = outline.makeView(withIdentifier: id, owner: self) as? VolumeCellView ?? {
            let c = VolumeCellView()
            c.identifier = id
            c.eject.target = self
            c.eject.action = #selector(ejectClicked(_:))
            return c
        }()
        let info = VolumeInfo(url)
        cell.name?.stringValue = node.title
        cell.imageView?.image = node.icon
        cell.free.stringValue = info.free.map { Format.roundedSize($0) + " frei" } ?? ""
        cell.toolTip = info.summary
        cell.setEjectable(info.isEjectable)
        cell.volumeURL = url
        return cell
    }

    @objc private func ejectClicked(_ sender: NSButton) {
        guard let cell = sender.superview as? VolumeCellView, let url = cell.volumeURL else { return }
        Self.eject(url, window: view.window)
    }

    static func eject(_ url: URL, window: NSWindow?) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            } catch {
                DispatchQueue.main.async {
                    FileOps.showError("„\(Format.displayName(url))“ konnte nicht ausgeworfen werden: \(error.localizedDescription)\n\nMöglicherweise wird noch eine Datei darauf verwendet.", window: window)
                }
            }
        }
    }

    var isNavigationSuppressed: Bool { suppressNavigation }
}

enum SidebarStyle {
    static let icon = NSColor.labelColor.withAlphaComponent(0.8)
    static let selection = NSColor.labelColor.withAlphaComponent(0.16)
    static let rowHeight: CGFloat = 32
    static let headerHeight: CGFloat = 19
    /// Abstand des Symbolfelds (20 pt breit) vom Rand der Seitenleiste
    static let iconInset: CGFloat = 16.5
    static let indentation: CGFloat = 14
    static let symbol = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .regular)

    /// Symbol und Name gleich angeordnet für Ordner und Laufwerke.
    static func arrange(_ image: NSImageView, _ text: NSTextField, in cell: NSView) {
        image.symbolConfiguration = symbol
        image.imageScaling = .scaleNone
        image.contentTintColor = icon
        text.font = .systemFont(ofSize: 13)
        text.lineBreakMode = .byTruncatingTail
        for v in [image, text] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(v)
        }
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 20),
            image.heightAnchor.constraint(equalToConstant: 20),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
    }
}

/// Die Markierung bleibt grau wie im Finder, auch wenn die Seitenleiste den Tastaturfokus hat.
final class SidebarRowView: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        SidebarStyle.selection.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 0), xRadius: 9, yRadius: 9).fill()
    }
}

final class SidebarOutlineView: NSOutlineView {
    weak var sidebar: SidebarController?

    private func isFolder(_ row: Int) -> Bool { (item(atRow: row) as? SidebarNode)?.isHeader == false }

    /// Alle Symbole stehen in einer Linie, der Pfeil zum Aufklappen sitzt deshalb am rechten Rand.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        let frame = super.frameOfOutlineCell(atRow: row)
        guard isFolder(row), !frame.isEmpty else { return frame }
        return NSRect(x: bounds.maxX - 14 - frame.width, y: frame.minY, width: frame.width, height: frame.height)
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let frame = super.frameOfCell(atColumn: column, row: row)
        guard isFolder(row) else { return frame }
        let x = SidebarStyle.iconInset + SidebarStyle.indentation * CGFloat(max(0, level(forRow: row) - 1))
        let arrow: CGFloat = isExpandable(item(atRow: row)) ? 30 : 16
        return NSRect(x: x, y: frame.minY, width: max(0, bounds.maxX - x - arrow), height: frame.height)
    }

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

/// Kapazität und Eigenschaften eines Laufwerks.
struct VolumeInfo {
    let free: Int64?
    let total: Int64?
    let isEjectable: Bool

    init(_ url: URL) {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey,
                                                  .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey])
        free = v?.volumeAvailableCapacityForImportantUsage
        total = v?.volumeTotalCapacity.map(Int64.init)
        isEjectable = url.path != "/" && (v?.volumeIsEjectable == true || v?.volumeIsRemovable == true || v?.volumeIsInternal == false)
    }

    var summary: String {
        guard let free, let total else { return "" }
        return "\(Format.size(free)) frei von \(Format.size(total))"
    }
}

/// Der Name ist bewusst nicht als `textField` hinterlegt: AppKit würde ihn in der markierten Zeile fett setzen.
class SidebarCellView: NSTableCellView {
    var name: NSTextField?
}

final class VolumeCellView: SidebarCellView {
    let free = NSTextField(labelWithString: "")
    let eject = NSButton(image: NSImage(systemSymbolName: "eject", accessibilityDescription: "Auswerfen")!,
                         target: nil, action: nil)
    var volumeURL: URL?
    private var ejectWidth: NSLayoutConstraint!

    func setEjectable(_ ejectable: Bool) {
        eject.isHidden = !ejectable
        ejectWidth.constant = ejectable ? 16 : 0
    }

    /// Lieber gar keine Angabe als eine abgeschnittene Zahl. Vollständig steht sie im Tooltip.
    override func layout() {
        super.layout()
        free.alphaValue = free.frame.width + 0.5 < free.intrinsicContentSize.width ? 0 : 1
    }

    init() {
        super.init(frame: .zero)
        let img = NSImageView()
        let t = NSTextField(labelWithString: "")
        SidebarStyle.arrange(img, t, in: self)
        // Der Name hat Vorrang; der freie Speicher wird bei schmalem Navigationsbereich zuerst gekürzt.
        t.setContentCompressionResistancePriority(.init(760), for: .horizontal)
        free.font = .systemFont(ofSize: 10)
        free.textColor = .secondaryLabelColor
        free.lineBreakMode = .byTruncatingHead
        free.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        eject.isBordered = false
        eject.bezelStyle = .inline
        eject.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        eject.contentTintColor = .secondaryLabelColor
        eject.toolTip = "Auswerfen"
        for v in [free, eject] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        imageView = img
        name = t
        ejectWidth = eject.widthAnchor.constraint(equalToConstant: 16)
        NSLayoutConstraint.activate([
            free.leadingAnchor.constraint(greaterThanOrEqualTo: t.trailingAnchor, constant: 6),
            free.centerYAnchor.constraint(equalTo: centerYAnchor),
            eject.leadingAnchor.constraint(equalTo: free.trailingAnchor, constant: 4),
            eject.trailingAnchor.constraint(equalTo: trailingAnchor),
            eject.centerYAnchor.constraint(equalTo: centerYAnchor),
            ejectWidth,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
