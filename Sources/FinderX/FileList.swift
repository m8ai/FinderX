import AppKit
import Quartz

enum FileColumn: String, CaseIterable {
    case name, modified, created, type, ext, size, folder

    /// Spalten, die sich ein- und ausblenden lassen; "Ordner" gibt es nur bei Suchergebnissen.
    static var allCases: [FileColumn] { [.name, .modified, .created, .type, .ext, .size] }

    var title: String {
        switch self {
        case .name: "Name"
        case .modified: "Änderungsdatum"
        case .created: "Erstellt"
        case .ext: "Erweiterung"
        case .type: "Typ"
        case .size: "Größe"
        case .folder: "Ordner"
        }
    }

    var width: CGFloat {
        switch self {
        case .name: 360
        case .modified, .created: 140
        case .ext: 90
        case .type: 170
        case .size: 90
        case .folder: 320
        }
    }

    var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }
}

/// Reihenfolge, Breite und Sichtbarkeit einer Spalte, wie vom Nutzer eingestellt.
struct ColumnState: Codable, Equatable {
    var column: FileColumn
    var width: Double
    var visible: Bool

    static let standard = FileColumn.allCases.map {
        ColumnState(column: $0, width: $0.width, visible: $0 != .created && $0 != .ext)
    }

    /// Ergänzt fehlende Spalten (nach einem Update) und sorgt dafür, dass der Name sichtbar bleibt.
    static func complete(_ saved: [ColumnState]) -> [ColumnState] {
        var result: [ColumnState] = []
        for var s in saved where s.column != .folder && !result.contains(where: { $0.column == s.column }) {
            if s.column == .name { s.visible = true }
            s.width = max(50, s.width)
            result.append(s)
        }
        return result + standard.filter { s in !result.contains { $0.column == s.column } }
    }
}

extension FileColumn: Codable {}

/// Detailansicht der Dateien (Name, Änderungsdatum, Typ, Größe).
final class FileListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate,
                                NSMenuDelegate, NSTextFieldDelegate,
                                NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout,
                                QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    weak var browser: BrowserViewController?
    let table = FileTableView()
    let collection = FileCollectionView()
    private let tableScroll = NSScrollView()
    private let collectionScroll = NSScrollView()
    private let flowLayout = NSCollectionViewFlowLayout()
    private(set) var mode: ViewMode = .details
    private(set) var items: [FileItem] = []
    private var allItems: [FileItem] = [] { didSet { allSorted = false } }
    /// `allItems` ist schon sortiert; dann muss beim Tippen im Suchfeld nur gefiltert werden.
    private var allSorted = false
    /// Zeile je Element, damit Rückmeldungen (Ordnergrößen) nicht die ganze Liste durchsuchen.
    private var rowIndex: [ObjectIdentifier: Int] = [:]
    private(set) var sortKey: FileColumn = .name
    private(set) var ascending = true
    private var renamingURL: URL?
    private var renameCancelled = false
    private var folderColumn: NSTableColumn!

    var filter: String = "" {
        didSet { if filter != oldValue { applyFilterAndSort(keepSelection: true) } }
    }

    var isSearchResults = false {
        didSet {
            applyingColumns = true
            defer { applyingColumns = false }
            folderColumn.isHidden = !isSearchResults
            // Bei Suchergebnissen steht "Ordner" direkt neben dem Namen.
            let idx = table.column(withIdentifier: FileColumn.folder.identifier)
            let name = table.column(withIdentifier: FileColumn.name.identifier)
            let to = idx < name ? name : name + 1
            if isSearchResults, idx != to { table.moveColumn(idx, toColumn: to) }
        }
    }

    // MARK: Spalten

    private let headerMenu = NSMenu()
    /// Die App ordnet gerade selbst Spalten um; das ist keine Einstellung des Nutzers.
    private var applyingColumns = false
    private var columnSavePending = false
    private var columnObserver: NSObjectProtocol?

    /// Übernimmt die gespeicherten Spalten (auch nach einer Änderung in einem anderen Tab).
    private func applyColumns() {
        applyingColumns = true
        defer { applyingColumns = false }
        for (i, state) in Preferences.columns.enumerated() {
            let from = table.column(withIdentifier: state.column.identifier)
            guard from >= 0 else { continue }
            if from != i { table.moveColumn(from, toColumn: i) }
            let c = table.tableColumns[i]
            if c.width != state.width { c.width = state.width }
            if c.isHidden == state.visible { c.isHidden = !state.visible }
        }
        if isSearchResults { isSearchResults = true } // "Ordner" wieder neben den Namen
    }

    private func saveColumns() {
        guard !applyingColumns, !columnSavePending else { return }
        columnSavePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.columnSavePending = false
            Preferences.columns = self.table.tableColumns.compactMap { c in
                guard let col = FileColumn(rawValue: c.identifier.rawValue), col != .folder else { return nil }
                return ColumnState(column: col, width: c.width, visible: !c.isHidden)
            }
        }
    }

    func tableViewColumnDidResize(_ notification: Notification) { saveColumns() }
    func tableViewColumnDidMove(_ notification: Notification) { saveColumns() }

    /// Rechtsklick auf den Spaltenkopf.
    private func fillHeaderMenu() {
        for state in ColumnState.standard.map(\.column) {
            // Der Name lässt sich nicht ausblenden.
            let i = NSMenuItem(title: state.title, action: state == .name ? nil : #selector(toggleColumn(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = state.rawValue
            i.state = Preferences.columns.first { $0.column == state }?.visible == true ? .on : .off
            headerMenu.addItem(i)
        }
        headerMenu.addItem(.separator())
        let reset = NSMenuItem(title: "Spalten zurücksetzen", action: #selector(resetColumns(_:)), keyEquivalent: "")
        reset.target = self
        headerMenu.addItem(reset)
    }

    @objc func toggleColumn(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let col = FileColumn(rawValue: raw), col != .name else { return }
        var columns = Preferences.columns
        guard let i = columns.firstIndex(where: { $0.column == col }) else { return }
        columns[i].visible.toggle()
        Preferences.columns = columns
    }

    @objc private func resetColumns(_ sender: Any?) { Preferences.columns = ColumnState.standard }

    deinit { columnObserver.map(NotificationCenter.default.removeObserver) }

    override func loadView() {
        let scroll = tableScroll
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        for col in FileColumn.allCases + [.folder] {
            let c = NSTableColumn(identifier: col.identifier)
            c.title = col.title
            c.width = col.width
            c.minWidth = 50
            c.sortDescriptorPrototype = NSSortDescriptor(key: col.rawValue, ascending: true)
            if col == .size { c.headerCell.alignment = .right }
            if col == .folder { c.isHidden = true; folderColumn = c }
            table.addTableColumn(c)
        }
        table.style = .fullWidth
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.controller = self
        table.sortDescriptors = [NSSortDescriptor(key: FileColumn.name.rawValue, ascending: true)]
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.draggingDestinationFeedbackStyle = .regular

        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        headerMenu.delegate = self
        table.headerView?.menu = headerMenu
        applyColumns()
        columnObserver = NotificationCenter.default.addObserver(
            forName: Preferences.columnsDidChange, object: nil, queue: .main) { [weak self] _ in self?.applyColumns() }

        scroll.documentView = table

        // Symbolansicht
        flowLayout.minimumInteritemSpacing = 4
        flowLayout.minimumLineSpacing = 6
        flowLayout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        collection.collectionViewLayout = flowLayout
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.controlBackgroundColor]
        collection.dataSource = self
        collection.delegate = self
        collection.controller = self
        collection.register(FileIconItem.self, forItemWithIdentifier: FileIconItem.identifier)
        collection.register(FileRowItem.self, forItemWithIdentifier: FileRowItem.identifier)
        collection.registerForDraggedTypes([.fileURL])
        collection.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        collection.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        collection.menu = menu
        collectionScroll.documentView = collection
        collectionScroll.hasVerticalScroller = true
        collectionScroll.autohidesScrollers = true
        collectionScroll.borderType = .noBorder
        collectionScroll.isHidden = true

        let container = NSView()
        for v in [tableScroll, collectionScroll] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                v.topAnchor.constraint(equalTo: container.topAnchor),
                v.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
        }
        view = container
    }

    // MARK: Daten

    /// Zeigt den Inhalt eines Ordners. Sind die meisten Einträge dieselben wie vorher (`FileItem.load` mit
    /// `reusing`), werden nur die geänderten Zeilen angepasst statt die ganze Liste neu aufzubauen.
    func setItems(_ newItems: [FileItem], select urls: [URL]? = nil, keepSelection: Bool = false) {
        let selected = keepSelection ? selectedItems : []
        let firstRow = selectedIndexes.first ?? -1
        let old = allItems
        allItems = newItems
        for item in allItems where item.isDirectory {
            if let size = FolderSizeCalculator.shared.cachedSize(item.url) { item.folderSize = size }
        }
        if !patchItems(from: old) { rebuild() }
        if let urls {
            select(urls)
        } else if keepSelection {
            var rows = rows(of: selected)
            if rows.isEmpty, firstRow >= 0, !items.isEmpty, !selected.isEmpty {
                // Ausgewähltes Element ist weg (z. B. gelöscht): Nachbarn markieren wie im Explorer.
                rows = [min(firstRow, items.count - 1)]
            }
            if rows != selectedIndexes { setSelection(rows, scroll: false) }
        } else {
            setSelection([], scroll: false)
            scrollToTop()
        }
        browser?.selectionChanged()
        startFolderSizes()
    }

    func appendItems(_ more: [FileItem]) {
        allItems += more
        applyFilterAndSort(keepSelection: true)
    }

    /// Alles neu zeichnen, z. B. nach geänderten Einstellungen.
    func refreshAll() { allSorted = false; applyFilterAndSort(keepSelection: true) }

    private func applyFilterAndSort(keepSelection: Bool, onlyIfChanged: Bool = false) {
        let selected = keepSelection ? selectedItems : []
        guard rebuild(onlyIfChanged: onlyIfChanged) else { return }
        if keepSelection { setSelection(rows(of: selected), scroll: false) }
        browser?.selectionChanged()
    }

    /// Filtert und sortiert alles neu und lädt die Ansicht.
    @discardableResult
    private func rebuild(onlyIfChanged: Bool = false) -> Bool {
        if !allSorted || sortKey == .size { // Ordnergrößen ändern sich nachträglich
            allItems.sort(by: precedes)
            allSorted = true
        }
        let list = filter.isEmpty ? allItems : allItems.filter(matchesFilter)
        if onlyIfChanged, list.elementsEqual(items, by: ===) { return false }
        items = list
        indexRows()
        reloadActiveView()
        return true
    }

    /// Passt nur die Zeilen an, die dazugekommen, verschwunden oder geändert sind.
    /// `false`, wenn sich zu viel geändert hat; dann ist ein kompletter Neuaufbau schneller.
    private func patchItems(from old: [FileItem]) -> Bool {
        guard !old.isEmpty, viewRowCount == items.count else { return false }
        let oldIDs = Set(old.map(ObjectIdentifier.init)), newIDs = Set(allItems.map(ObjectIdentifier.init))
        let removed = IndexSet(items.indices.filter { !newIDs.contains(ObjectIdentifier(items[$0])) })
        let changed = allItems.filter { !oldIDs.contains(ObjectIdentifier($0)) }
        guard removed.count + changed.count <= min(500, items.count / 2 + 10) else { return false }

        // Geänderte Ordner behalten ihre Größe, bis die neue berechnet ist (sonst flackert die Spalte).
        let gone = Dictionary(removed.map { (items[$0].url, items[$0].folderSize) }, uniquingKeysWith: { a, _ in a })
        for item in changed where item.isDirectory && item.folderSize == nil { item.folderSize = gone[item.url] ?? nil }

        let added = changed.filter(matchesFilter).sorted(by: precedes)
        if removed.isEmpty, added.isEmpty { return true }
        var list = items
        for r in removed.reversed() { list.remove(at: r) }
        var inserted = IndexSet()
        var low = 0
        for item in added {
            var high = list.count
            while low < high {
                let mid = (low + high) / 2
                if precedes(list[mid], item) { low = mid + 1 } else { high = mid }
            }
            list.insert(item, at: low)
            inserted.insert(low)
            low += 1
        }
        items = list
        indexRows()
        if mode == .details {
            table.beginUpdates()
            table.removeRows(at: removed, withAnimation: [])
            table.insertRows(at: inserted, withAnimation: [])
            table.endUpdates()
        } else {
            let paths = { (rows: IndexSet) in Set(rows.map { IndexPath(item: $0, section: 0) }) }
            collection.performBatchUpdates({
                collection.deleteItems(at: paths(removed))
                collection.insertItems(at: paths(inserted))
            }, completionHandler: nil)
        }
        if sortKey == .size { scheduleResort() } // Größen könnten sich inzwischen geändert haben
        return true
    }

    /// So viele Zeilen kennt die aktive Ansicht gerade.
    private var viewRowCount: Int {
        mode == .details ? table.numberOfRows : collection.numberOfItems(inSection: 0)
    }

    private func indexRows() {
        rowIndex = Dictionary(uniqueKeysWithValues: items.enumerated().map { (ObjectIdentifier($0.element), $0.offset) })
    }

    /// Zeilen dieser Einträge; neu eingelesene werden über ihren Pfad wiedergefunden.
    private func rows(of wanted: [FileItem]) -> IndexSet {
        var rows = IndexSet()
        var missing: Set<URL> = []
        for item in wanted {
            if let r = rowIndex[ObjectIdentifier(item)] { rows.insert(r) } else { missing.insert(item.url) }
        }
        if !missing.isEmpty { rows.formUnion(IndexSet(items.indices.filter { missing.contains(items[$0].url) })) }
        return rows
    }

    private func matchesFilter(_ item: FileItem) -> Bool {
        if filter.isEmpty || item.name.localizedCaseInsensitiveContains(filter) { return true }
        let shown = item.displayName
        return shown != item.name && shown.localizedCaseInsensitiveContains(filter)
    }

    private func precedes(_ a: FileItem, _ b: FileItem) -> Bool {
        // Ordner immer zuerst (Explorer-Verhalten).
        if a.isFolder != b.isFolder { return a.isFolder }
        let result: ComparisonResult
        switch sortKey {
        case .name: result = a.displayName.localizedStandardCompare(b.displayName)
        case .modified: result = compare(a.modified ?? .distantPast, b.modified ?? .distantPast)
        case .created: result = compare(a.created ?? .distantPast, b.created ?? .distantPast)
        case .type: result = a.typeDescription.localizedStandardCompare(b.typeDescription)
        case .ext: result = a.fileExtension.localizedStandardCompare(b.fileExtension)
        case .size: result = compare(a.sizeForSorting, b.sizeForSorting)
        case .folder: result = a.url.deletingLastPathComponent().path.localizedStandardCompare(b.url.deletingLastPathComponent().path)
        }
        if result == .orderedSame { return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending }
        return ascending ? result == .orderedAscending : result == .orderedDescending
    }

    private func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }

    func setSort(_ key: FileColumn, ascending: Bool) {
        table.sortDescriptors = [NSSortDescriptor(key: key.rawValue, ascending: ascending)]
    }

    private var resortPending = false

    /// Nachträglich berechnete Ordnergrößen einsortieren: gebündelt, damit die Liste nicht bei jeder
    /// einzelnen Größe springt, und nicht mitten im Umbenennen oder Ziehen.
    private func scheduleResort() {
        guard !resortPending else { return }
        resortPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.resortPending = false
            guard self.sortKey == .size else { return }
            if self.isRenaming || NSEvent.pressedMouseButtons != 0 { self.scheduleResort(); return }
            self.applyFilterAndSort(keepSelection: true, onlyIfChanged: true)
        }
    }

    func cancelFolderSizes() {
        FolderSizeCalculator.shared.cancel(owner: self)
    }

    private func startFolderSizes() {
        guard Preferences.computeFolderSizes, !isSearchResults else { return }
        for item in allItems where item.isDirectory && FolderSizeCalculator.shared.cachedSize(item.url) == nil
            && !Privacy.wouldAsk(toMeasure: item.url) {
            FolderSizeCalculator.shared.calculate(item.url, owner: self) { [weak self, weak item] size in
                guard let self, let item else { return }
                item.folderSize = size
                if self.sortKey == .size { self.scheduleResort() }
                // Zelle direkt aktualisieren statt die Zeile neu zu laden (würde ein laufendes Umbenennen abbrechen).
                if let row = self.rowIndex[ObjectIdentifier(item)], row < self.items.count, self.items[row] === item {
                    if self.mode == .details {
                        if row < self.table.numberOfRows,
                           let cell = self.table.view(atColumn: self.table.column(withIdentifier: FileColumn.size.identifier),
                                                      row: row, makeIfNecessary: false) as? NSTableCellView {
                            cell.textField?.stringValue = Format.size(size)
                        }
                    } else if !self.mode.isGrid, !self.isRenaming, row < self.collection.numberOfItems(inSection: 0),
                              let cell = self.collection.item(at: IndexPath(item: row, section: 0)) as? FileRowItem {
                        cell.configure(item, mode: self.mode, dimmed: self.isDimmed(item),
                                       scale: self.view.window?.backingScaleFactor ?? 2)
                    }
                }
                if self.selectedIndexes.contains(where: { $0 < self.items.count && self.items[$0] === item }) {
                    self.browser?.selectionChanged()
                }
            }
        }
    }

    // MARK: Auswahl

    var selectedIndexes: IndexSet {
        mode == .details ? table.selectedRowIndexes : IndexSet(collection.selectionIndexPaths.map(\.item))
    }

    var selectedItems: [FileItem] {
        selectedIndexes.compactMap { $0 < items.count ? items[$0] : nil }
    }

    /// Auswahl in der aktiven Ansicht setzen.
    func setSelection(_ indexes: IndexSet, scroll: Bool = true) {
        let valid = indexes.filteredIndexSet { $0 < items.count }
        if mode == .details {
            table.selectRowIndexes(valid, byExtendingSelection: false)
            if scroll, let first = valid.first { table.scrollRowToVisible(first) }
        } else {
            collection.selectionIndexPaths = Set(valid.map { IndexPath(item: $0, section: 0) })
            if scroll, let first = valid.first {
                collection.scrollToItems(at: [IndexPath(item: first, section: 0)], scrollPosition: .nearestHorizontalEdge)
            }
            selectionDidChange() // programmatische Auswahl meldet die Sammlungsansicht nicht
        }
    }

    func selectAllItems() {
        focus()
        setSelection(IndexSet(integersIn: 0..<items.count), scroll: false)
    }

    /// Tastaturfokus auf die aktive Ansicht.
    func focus() {
        view.window?.makeFirstResponder(activeView)
    }

    var activeView: NSView { mode == .details ? table : collection }

    /// Rechteck des ersten ausgewählten Elements (für das Teilen-Menü).
    var selectionAnchor: (NSView, NSRect) {
        guard let first = selectedIndexes.first else { return (activeView, activeView.visibleRect) }
        if mode == .details { return (table, table.rect(ofRow: first)) }
        let frame = collection.frameForItem(at: first)
        return (collection, frame)
    }

    private func selectionDidChange() {
        browser?.selectionChanged()
        quickLookSelectionChanged()
    }

    private func reloadActiveView() {
        if mode == .details { table.reloadData() } else { collection.reloadData() }
    }

    private func scrollToTop() {
        if mode == .details { table.scrollRowToVisible(0) } else { collection.scroll(.zero) }
    }

    var selectedURLs: [URL] { selectedItems.map(\.url) }

    func select(_ urls: [URL], scroll: Bool = true) {
        let wanted = Set(urls.map(\.pathKey))
        // Elternordner nur einmal je Ordner auflösen statt realpath für jedes Element.
        let keys = PathKeyResolver()
        let rows = IndexSet(items.indices.filter { wanted.contains(keys.key(for: items[$0].url)) })
        setSelection(rows, scroll: scroll)
    }

    func invertSelection() {
        let all = IndexSet(integersIn: 0..<items.count)
        setSelection(all.subtracting(selectedIndexes), scroll: false)
    }

    func refreshCutState() {
        if mode != .details {
            for ip in collection.indexPathsForVisibleItems() where ip.item < items.count {
                collection.item(at: ip)?.view.alphaValue = isDimmed(items[ip.item]) ? 0.5 : 1
            }
            return
        }
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
                         columnIndexes: [table.column(withIdentifier: FileColumn.name.identifier)])
        for row in visible.location..<(visible.location + visible.length) {
            if let rv = table.rowView(atRow: row, makeIfNecessary: false) { applyDimming(rv, row: row) }
        }
    }

    private func applyDimming(_ rowView: NSTableRowView, row: Int) {
        guard row < items.count else { return }
        rowView.alphaValue = isDimmed(items[row]) ? 0.5 : 1
    }

    /// Ausgeschnittene und ausgeblendete Elemente erscheinen blass (wie im Explorer).
    private func isDimmed(_ item: FileItem) -> Bool {
        FileClipboard.shared.isMarkedAsCut(item.url) || item.isHidden
    }

    // MARK: Umbenennen (F2)

    func beginRename(_ url: URL) {
        let key = url.pathKey
        let keys = PathKeyResolver()
        guard let row = items.firstIndex(where: { keys.key(for: $0.url) == key }) else { return }
        setSelection([row], scroll: true)
        guard let field = nameField(forRow: row) else { return }
        let item = items[row]
        renamingURL = item.url
        renameCancelled = false
        field.stringValue = item.name
        field.isEditable = true
        field.isSelectable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.textColor = .textColor
        view.window?.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            let name = item.name as NSString
            let ext = (item.name as NSString).pathExtension
            if !item.isDirectory, !ext.isEmpty {
                editor.selectedRange = NSRange(location: 0, length: name.length - (ext as NSString).length - 1)
            } else {
                editor.selectAll(nil)
            }
        }
    }

    private func nameField(forRow row: Int) -> NSTextField? {
        if mode == .details {
            let nameCol = table.column(withIdentifier: FileColumn.name.identifier)
            return (table.view(atColumn: nameCol, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField
        }
        collection.layoutSubtreeIfNeeded()
        guard let item = collection.item(at: IndexPath(item: row, section: 0)),
              let field = item.textField else { return nil }
        field.delegate = self
        return field
    }

    var isRenaming: Bool { renamingURL != nil }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard renamingURL != nil else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            renameCancelled = true
            focus()
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            focus()
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let url = renamingURL else { return }
        renamingURL = nil
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.textColor = .labelColor
        let newName = field.stringValue
        if !renameCancelled, let newURL = FileOps.rename(url, to: newName, window: view.window) {
            browser?.reloadDirectory(select: [newURL])
        } else if let row = items.firstIndex(where: { $0.url == url }) {
            if mode == .details {
                table.reloadData(forRowIndexes: [row], columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            } else {
                field.stringValue = items[row].displayName
            }
        }
        browser?.renameDidEnd()
        if view.window?.firstResponder !== activeView { focus() }
    }

    // MARK: Table Data Source / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let col = FileColumn(rawValue: tableColumn.identifier.rawValue), row < items.count else { return nil }
        let item = items[row]
        let cell = makeCell(for: col)
        switch col {
        case .name:
            cell.textField?.stringValue = item.displayName
            cell.imageView?.image = item.icon
            cell.toolTip = item.name
        case .modified:
            cell.textField?.stringValue = item.modified.map(Format.date.string) ?? ""
        case .created:
            cell.textField?.stringValue = item.created.map(Format.date.string) ?? ""
        case .ext:
            cell.textField?.stringValue = item.fileExtension
        case .type:
            cell.textField?.stringValue = item.typeDescription
        case .size:
            cell.toolTip = nil
            if item.isDirectory {
                var text = item.folderSize.map(Format.size) ?? ""
                if item.folderSize == nil, Preferences.computeFolderSizes, !isSearchResults {
                    let guarded = Privacy.wouldAsk(toMeasure: item.url)
                    text = guarded ? "–" : "…"
                    if guarded { cell.toolTip = "Geschützter Ordner: Die Größe wird nur mit Festplattenvollzugriff berechnet (Einstellungen, ⌘,)." }
                }
                cell.textField?.stringValue = text
            } else {
                cell.textField?.stringValue = item.fileSize.map(Format.size) ?? ""
            }
        case .folder:
            cell.textField?.stringValue = item.url.deletingLastPathComponent().path
                .replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        }
        return cell
    }

    private func makeCell(for col: FileColumn) -> NSTableCellView {
        let id = NSUserInterfaceItemIdentifier("cell." + col.rawValue)
        if let c = table.makeView(withIdentifier: id, owner: self) as? NSTableCellView { return c }
        let c = NSTableCellView()
        c.identifier = id
        let t = NSTextField(labelWithString: "")
        t.lineBreakMode = .byTruncatingMiddle
        t.font = .systemFont(ofSize: 13)
        t.translatesAutoresizingMaskIntoConstraints = false
        t.cell?.isScrollable = col == .name
        c.addSubview(t)
        c.textField = t
        if col == .name {
            t.delegate = self
            t.lineBreakMode = .byTruncatingTail
            let img = NSImageView()
            img.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(img)
            c.imageView = img
            NSLayoutConstraint.activate([
                img.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 4),
                img.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                img.widthAnchor.constraint(equalToConstant: 16),
                img.heightAnchor.constraint(equalToConstant: 16),
                t.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 6),
            ])
        } else {
            t.textColor = .secondaryLabelColor
            t.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2).isActive = true
            if col == .size { t.alignment = .right }
        }
        NSLayoutConstraint.activate([
            t.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
            t.centerYAnchor.constraint(equalTo: c.centerYAnchor),
        ])
        return c
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        applyDimming(rowView, row: row)
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let d = tableView.sortDescriptors.first, let key = d.key, let col = FileColumn(rawValue: key) else { return }
        allSorted = false
        sortKey = col
        ascending = d.ascending
        applyFilterAndSort(keepSelection: true)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        selectionDidChange()
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier == FileColumn.name.identifier ? items[row].displayName : nil
    }

    @objc private func doubleClicked(_ sender: Any?) {
        guard table.clickedRow >= 0 else { return }
        browser?.openSelection(nil)
    }

    // MARK: Drag & Drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        items[row].url as NSURL
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        if op == .on, row >= 0, row < items.count, items[row].isFolder {
            return DropHelper.operation(for: info, into: items[row].url)
        }
        guard let dir = browser?.dropDirectory else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return DropHelper.operation(for: info, into: dir)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation op: NSTableView.DropOperation) -> Bool {
        let target: URL?
        if row >= 0, row < items.count, op == .on, items[row].isFolder {
            target = items[row].url
        } else {
            target = browser?.dropDirectory
        }
        guard let target else { return false }
        return browser?.performDrop(info, into: target) ?? false
    }

    // MARK: Kontextmenü

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === headerMenu { fillHeaderMenu(); return }
        guard let browser else { return }
        let row = mode == .details ? table.clickedRow : collection.clickedIndex
        if row >= 0, !selectedIndexes.contains(row) {
            setSelection([row], scroll: false)
        }
        func add(_ title: String, _ action: Selector, _ symbol: String? = nil, object: Any? = nil) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = browser
            i.representedObject = object
            if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            menu.addItem(i)
        }

        if row >= 0 {
            let sel = selectedItems
            add("Öffnen", #selector(BrowserViewController.openSelection(_:)), "arrow.up.forward.square")
            if sel.contains(where: \.isFolder) {
                add("In neuem Tab öffnen", #selector(BrowserViewController.openInNewTab(_:)), "plus.square.on.square")
            }
            if sel.count == 1, !sel[0].isFolder {
                let openWith = NSMenuItem(title: "Öffnen mit", action: nil, keyEquivalent: "")
                openWith.image = NSImage(systemSymbolName: "app.badge", accessibilityDescription: nil)
                openWith.submenu = openWithMenu(for: sel[0].url)
                menu.addItem(openWith)
            }
            menu.addItem(.separator())
            add("Ausschneiden", #selector(BrowserViewController.cut(_:)), "scissors")
            add("Kopieren", #selector(BrowserViewController.copy(_:)), "doc.on.doc")
            if sel.count == 1, sel[0].isFolder, FileClipboard.shared.canPaste {
                add("Einfügen in Ordner", #selector(BrowserViewController.paste(_:)), "doc.on.clipboard", object: sel[0].url)
            }
            menu.addItem(.separator())
            add("Kopieren nach …", #selector(BrowserViewController.copyTo(_:)), "doc.on.doc")
            add("Verschieben nach …", #selector(BrowserViewController.moveTo(_:)), "folder")
            menu.addItem(.separator())
            add("Komprimieren (ZIP)", #selector(BrowserViewController.compressSelection(_:)), "doc.zipper")
            if sel.contains(where: { $0.url.pathExtension.lowercased() == "zip" }) {
                add("Alle extrahieren …", #selector(BrowserViewController.extractSelection(_:)), "arrow.up.bin")
            }
            menu.addItem(.separator())
            add("Umbenennen", #selector(BrowserViewController.renameSelection(_:)), "character.cursor.ibeam")
            add("Löschen", #selector(BrowserViewController.moveToTrash(_:)), "trash")
            add("Teilen …", #selector(BrowserViewController.share(_:)), "square.and.arrow.up")
            menu.addItem(.separator())
            add("Als Pfad kopieren", #selector(BrowserViewController.copyPath(_:)), "link")
            if sel.count == 1, sel[0].isFolder {
                add("Im Terminal öffnen", #selector(BrowserViewController.openInTerminal(_:)), "terminal")
                add("An Schnellzugriff anheften", #selector(BrowserViewController.pinToQuickAccess(_:)), "pin")
            }
            if isSearchResults {
                add("Dateipfad öffnen", #selector(BrowserViewController.openContainingFolder(_:)), "folder")
            }
            add("Im Finder zeigen", #selector(BrowserViewController.revealInFinder(_:)), "macwindow")
            menu.addItem(.separator())
            add("Eigenschaften", #selector(BrowserViewController.showProperties(_:)), "info.circle")
        } else {
            setSelection([], scroll: false)
            let newItem = NSMenuItem(title: "Neu", action: nil, keyEquivalent: "")
            newItem.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: nil)
            let sub = NSMenu()
            for (t, a, s) in [("Ordner", #selector(BrowserViewController.newFolder(_:)), "folder"),
                              ("Textdokument", #selector(BrowserViewController.newTextFile(_:)), "doc.text")] {
                let i = NSMenuItem(title: t, action: a, keyEquivalent: "")
                i.target = browser
                i.image = NSImage(systemSymbolName: s, accessibilityDescription: nil)
                sub.addItem(i)
            }
            newItem.submenu = sub
            menu.addItem(newItem)
            add("Einfügen", #selector(BrowserViewController.paste(_:)), "doc.on.clipboard")
            menu.addItem(.separator())
            let sortItem = NSMenuItem(title: "Sortieren nach", action: nil, keyEquivalent: "")
            sortItem.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: nil)
            let sortMenu = NSMenu()
            for col in FileColumn.allCases {
                let i = NSMenuItem(title: col.title, action: #selector(BrowserViewController.sortBy(_:)), keyEquivalent: "")
                i.target = browser
                i.representedObject = col.rawValue
                i.state = col == sortKey ? .on : .off
                sortMenu.addItem(i)
            }
            sortItem.submenu = sortMenu
            menu.addItem(sortItem)
            add("Aktualisieren", #selector(BrowserViewController.refresh(_:)), "arrow.clockwise")
            menu.addItem(.separator())
            add("Im Terminal öffnen", #selector(BrowserViewController.openInTerminal(_:)), "terminal")
            add("Als Pfad kopieren", #selector(BrowserViewController.copyPath(_:)), "link")
            add("Eigenschaften", #selector(BrowserViewController.showProperties(_:)), "info.circle")
        }
    }

    private func openWithMenu(for url: URL) -> NSMenu {
        let menu = NSMenu()
        let ws = NSWorkspace.shared
        let defaultApp = ws.urlForApplication(toOpen: url)
        var apps = ws.urlsForApplications(toOpen: url)
        if let defaultApp { apps.removeAll { $0 == defaultApp }; apps.insert(defaultApp, at: 0) }
        for app in apps.prefix(20) {
            var title = FileManager.default.displayName(atPath: app.path)
            if app == defaultApp { title += " (Standard)" }
            let item = NSMenuItem(title: title, action: #selector(openWithApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = (url, app)
            let icon = ws.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let other = NSMenuItem(title: "Andere App auswählen …", action: #selector(chooseOtherApp(_:)), keyEquivalent: "")
        other.target = self
        other.representedObject = url
        menu.addItem(other)
        return menu
    }

    @objc private func openWithApp(_ sender: NSMenuItem) {
        guard let (file, app) = sender.representedObject as? (URL, URL) else { return }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func chooseOtherApp(_ sender: NSMenuItem) {
        guard let file = sender.representedObject as? URL else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Öffnen"
        guard panel.runModal() == .OK, let app = panel.url else { return }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

// MARK: - Ansichtsmodus, Symbolansicht, Quick Look

extension FileListController {
    func setMode(_ newMode: ViewMode) {
        guard newMode != mode else { return }
        let selection = selectedIndexes
        let hadFocus = view.window?.firstResponder === activeView
        mode = newMode
        tableScroll.isHidden = newMode != .details
        collectionScroll.isHidden = newMode == .details
        if newMode != .details {
            let horizontal = newMode == .list // "Liste" läuft spaltenweise von oben nach unten
            flowLayout.scrollDirection = horizontal ? .horizontal : .vertical
            flowLayout.minimumInteritemSpacing = newMode.isGrid ? 4 : 2
            flowLayout.minimumLineSpacing = newMode.isGrid ? 6 : (horizontal ? 12 : 2)
            collectionScroll.hasHorizontalScroller = horizontal
            collectionScroll.hasVerticalScroller = !horizontal
            collection.reloadData()
            collection.collectionViewLayout?.invalidateLayout()
        } else {
            table.reloadData()
        }
        setSelection(selection, scroll: true)
        if hadFocus { focus() }
    }

    /// Strg+Mausrad
    func zoom(bigger: Bool) {
        browser?.applyViewMode(mode.step(bigger: bigger))
    }

    // MARK: Collection Data Source / Delegate

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let scale = view.window?.backingScaleFactor ?? 2
        guard indexPath.item < items.count else {
            return collectionView.makeItem(withIdentifier: FileIconItem.identifier, for: indexPath)
        }
        let item = items[indexPath.item]
        if mode.isGrid {
            let cell = collectionView.makeItem(withIdentifier: FileIconItem.identifier, for: indexPath)
            (cell as? FileIconItem)?.configure(item, iconSize: mode.iconSize, dimmed: isDimmedItem(item), scale: scale)
            return cell
        }
        let cell = collectionView.makeItem(withIdentifier: FileRowItem.identifier, for: indexPath)
        (cell as? FileRowItem)?.configure(item, mode: mode, dimmed: isDimmedItem(item), scale: scale)
        return cell
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> NSSize {
        if mode == .content {
            return NSSize(width: max(320, collectionView.bounds.width - 20), height: mode.itemSize.height)
        }
        return mode.itemSize
    }

    private func isDimmedItem(_ item: FileItem) -> Bool {
        FileClipboard.shared.isMarkedAsCut(item.url) || item.isHidden
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        browser?.selectionChanged()
        quickLookSelectionChanged()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        browser?.selectionChanged()
        quickLookSelectionChanged()
    }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>,
                        with event: NSEvent) -> Bool { true }

    func collectionView(_ collectionView: NSCollectionView,
                        pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        items[indexPath.item].url as NSURL
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop info: NSDraggingInfo,
                        proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let index = (proposedIndexPath.pointee as IndexPath).item
        if dropOperation.pointee == .on, index < items.count, items[index].isFolder {
            return DropHelper.operation(for: info, into: items[index].url)
        }
        guard let dir = browser?.dropDirectory else { return [] }
        return DropHelper.operation(for: info, into: dir)
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        let target: URL?
        if dropOperation == .on, indexPath.item < items.count, items[indexPath.item].isFolder {
            target = items[indexPath.item].url
        } else {
            target = browser?.dropDirectory
        }
        guard let target else { return false }
        return browser?.performDrop(info, into: target) ?? false
    }

    // MARK: Quick Look (Leertaste)

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else if !selectedURLs.isEmpty {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func quickLookSelectionChanged() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
              panel.isVisible, panel.dataSource === self else { return }
        panel.reloadData()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selectedURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let urls = selectedURLs
        return index < urls.count ? urls[index] as NSURL : nil
    }

    /// Pfeiltasten im Vorschaufenster blättern durch die Liste.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown, (123...126).contains(event.keyCode) {
            activeView.keyDown(with: event)
            return true
        }
        return false
    }
}

/// Tabelle (Detailansicht) mit Windows-Tastenbelegung.
final class FileTableView: NSTableView {
    weak var controller: FileListController?
    private var zoomAccumulator: CGFloat = 0

    override func keyDown(with event: NSEvent) {
        if let controller, let browser = controller.browser,
           FileKeys.handle(event, browser: browser, list: controller) { return }
        super.keyDown(with: event)
    }

    /// Mittlere Maustaste auf einem Ordner öffnet ihn in einem neuen Tab.
    override func otherMouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if event.buttonNumber == 2, row >= 0, let item = controller?.items[row], item.isFolder {
            controller?.browser?.openTab(item.url, inBackground: true)
        } else {
            super.otherMouseDown(with: event)
        }
    }

    /// Klick auf leere Fläche hebt die Auswahl auf.
    override func mouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row < 0 { deselectAll(nil) }
        super.mouseDown(with: event)
    }

    /// Strg/⌘ + Mausrad wechselt zur Symbolansicht.
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.control) || event.modifierFlags.contains(.command) {
            zoomAccumulator += event.scrollingDeltaY
            if abs(zoomAccumulator) > 12 {
                controller?.zoom(bigger: zoomAccumulator > 0)
                zoomAccumulator = 0
            }
            return
        }
        super.scrollWheel(with: event)
    }
}
