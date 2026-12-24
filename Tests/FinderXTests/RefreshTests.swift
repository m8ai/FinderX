import AppKit
import XCTest
@testable import FinderX

/// Aktualisierung der Liste, Spalten und Dateiendungen.
final class RefreshTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        _ = NSApplication.shared
        useTestPreferences()
        root = try makeTestFolder()
    }

    private func write(_ name: String, _ bytes: Int = 1) throws {
        try Data(count: bytes).write(to: root.appendingPathComponent(name))
    }

    private func load(_ known: [FileItem] = []) throws -> [FileItem] {
        try FileItem.load(directory: root, showHidden: false, reusing: known)
    }

    func testLoadReusesOnlyUnchangedItems() throws {
        for n in ["bleibt", "waechst", "rechte", "weg", "alt"] { try write(n) }
        try fm.createDirectory(at: root.appendingPathComponent("ordner"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("ziel"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("ziel"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("link2"), withDestinationURL: root.appendingPathComponent("ordner"))
        let first = try load()
        let before = Dictionary(uniqueKeysWithValues: first.map { ($0.name, $0) })
        XCTAssertTrue(before["link"]!.isFolder)

        try write("waechst", 500)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: root.appendingPathComponent("rechte").path)
        try fm.removeItem(at: root.appendingPathComponent("weg"))
        try fm.moveItem(at: root.appendingPathComponent("alt"), to: root.appendingPathComponent("umbenannt"))
        try fm.removeItem(at: root.appendingPathComponent("ziel")) // Symlink zeigt jetzt ins Leere
        try write("neu")
        try write("ordner/kind")
        let after = Dictionary(uniqueKeysWithValues: try load(first).map { ($0.name, $0) })

        XCTAssertEqual(after.keys.sorted(), ["bleibt", "link", "link2", "neu", "ordner", "rechte", "umbenannt", "waechst"])
        for (name, item) in after {
            XCTAssertEqual(before[name] === item, ["bleibt", "link2"].contains(name), name)
        }
        XCTAssertEqual(after["waechst"]!.fileSize, 500)
        XCTAssertFalse(after["link"]!.isFolder)
    }

    /// Typ und Ordnername werden abgekürzt ermittelt; es muss dasselbe herauskommen wie bei macOS.
    func testTypeAndNameMatchSystem() throws {
        for n in ["a.txt", "b.TXT", "c.jpg", "ohne", "x.unbekannt9", "y.unbekannt8", ".punkt", "z.tar.gz", "skript.sh"] { try write(n) }
        for d in ["Ordner", "Ordner.txt", "Paket.app"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: root.appendingPathComponent("link.txt"), withDestinationURL: root.appendingPathComponent("a.txt"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("ordnerlink"), withDestinationURL: root.appendingPathComponent("Ordner"))
        var checked = 0
        for folder in [root!, URL(fileURLWithPath: "/System/Library/CoreServices"), URL(fileURLWithPath: "/Library")] {
            for item in try FileItem.load(directory: folder, showHidden: true) {
                let v = try URL(fileURLWithPath: item.url.path)
                    .resourceValues(forKeys: [.localizedTypeDescriptionKey, .localizedNameKey])
                XCTAssertEqual(item.typeDescription, v.localizedTypeDescription, item.url.path)
                XCTAssertEqual(item.displayName, item.isDirectory ? v.localizedName : item.name, item.url.path)
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 40)
    }

    /// Beim Tippen wird nur gefiltert, nicht neu sortiert: Die Reihenfolge muss trotzdem immer stimmen.
    func testFilteringKeepsOrder() throws {
        for i in 0..<80 { try write("Datei \(i * 37 % 80).\(["txt", "jpg"][i % 2])", i * 13 % 50) }
        let list = FileListController()
        _ = list.view
        let items = try load()
        list.setItems(items)
        func check(_ context: String) {
            let fresh = FileListController()
            _ = fresh.view
            fresh.setSort(list.sortKey, ascending: list.ascending)
            fresh.filter = list.filter
            fresh.setItems(items.shuffled())
            XCTAssertEqual(list.items.map(\.name), fresh.items.map(\.name), context)
        }
        for (key, ascending) in [(FileColumn.name, true), (.name, false), (.size, false), (.type, true), (.modified, true)] {
            list.setSort(key, ascending: ascending)
            for f in ["1", "12", "1", "", "jpg", ""] { list.filter = f; check("\(key) \(ascending) '\(f)'") }
            list.filter = "2"
        }
        list.setSort(.name, ascending: true)
        list.filter = "txt"
        Preferences.showExtensions = false
        list.refreshAll()
        check("ohne Endungen")
        XCTAssertEqual(list.items.count, 40) // der echte Name zählt weiter
    }

    /// Zufällige Änderungen: Die angepasste Liste muss jedes Mal einer frisch aufgebauten gleichen,
    /// samt Zeilen in der Ansicht und Auswahl.
    func testPatchedListEqualsRebuiltList() throws {
        var rng = SystemRandomNumberGenerator()
        for i in 0..<60 { try write("Datei \(i).\(["txt", "jpg", "zip"][i % 3])", i % 7) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let list = FileListController()
        window.contentView = list.view
        var counter = 0
        for (mode, key, filter) in [(ViewMode.details, FileColumn.name, ""), (.details, .size, ""), (.details, .ext, "1"),
                                    (.details, .modified, ""), (.large, .name, ""), (.list, .type, ""), (.content, .created, "2")] {
            list.setMode(mode)
            list.setSort(key, ascending: counter % 2 == 0)
            list.filter = filter
            var items = try load()
            list.setItems(items)
            for _ in 0..<12 {
                let selected = Set(list.items.indices.filter { _ in Int.random(in: 0..<4, using: &rng) == 0 })
                list.setSelection(IndexSet(selected), scroll: false)
                let selectedNames = Set(list.selectedItems.map(\.name))
                let names = items.map(\.name).shuffled()
                for n in names.prefix(3) { try fm.removeItem(at: root.appendingPathComponent(n)) }
                for n in names.dropFirst(3).filter({ !$0.hasPrefix("Ordner") }).prefix(2) { try write(n, Int.random(in: 0..<900)) }
                for _ in 0..<3 {
                    counter += 1
                    if counter % 5 == 0 {
                        try fm.createDirectory(at: root.appendingPathComponent("Ordner \(counter)"), withIntermediateDirectories: true)
                    } else {
                        try write("Neu \(counter).txt", counter % 11)
                    }
                }
                items = try load(items)
                list.setItems(items, keepSelection: true)

                let fresh = FileListController()
                _ = fresh.view
                fresh.setSort(key, ascending: list.ascending)
                fresh.filter = filter
                let context = "\(mode) \(key) \(filter)"
                if key != .size { // Ordnergrößen kommen nachträglich an
                    fresh.setItems(try load())
                    XCTAssertEqual(list.items.map(\.name), fresh.items.map(\.name), context)
                } else {
                    XCTAssertEqual(Set(list.items.map(\.name)), Set(items.map(\.name)), context)
                }
                fresh.cancelFolderSizes()
                let rows = mode == .details ? list.table.numberOfRows : list.collection.numberOfItems(inSection: 0)
                XCTAssertEqual(rows, list.items.count, context)
                let expected = selectedNames.intersection(items.map(\.name))
                if !expected.isEmpty { XCTAssertEqual(Set(list.selectedItems.map(\.name)), expected, context) }
                window.contentView!.layoutSubtreeIfNeeded()
                if mode == .details {
                    let nameColumn = list.table.column(withIdentifier: FileColumn.name.identifier)
                    for row in list.items.indices {
                        let cell = list.table.view(atColumn: nameColumn, row: row, makeIfNecessary: true) as? NSTableCellView
                        XCTAssertEqual(cell?.textField?.stringValue, list.items[row].name, context)
                    }
                } else {
                    for path in list.collection.indexPathsForVisibleItems() {
                        let cell = list.collection.item(at: path)
                        XCTAssertEqual((cell as? FileIconItem)?.url ?? (cell as? FileRowItem)?.url, list.items[path.item].url, context)
                    }
                }
            }
        }
        list.cancelFolderSizes()
    }

    private func openBrowser() -> (BrowserViewController, NSWindow) {
        let b = BrowserViewController(initialURL: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentViewController = b
        waitFor { !b.fileList.items.isEmpty }
        return (b, window)
    }

    /// Eine Änderung von außen darf laufendes Umbenennen nicht abbrechen und wird danach nachgeholt.
    func testExternalChangeDoesNotInterruptRename() throws {
        try write("a.txt")
        let (b, window) = openBrowser()
        defer { b.tearDown() }
        b.fileList.beginRename(root.appendingPathComponent("a.txt"))
        XCTAssertTrue(b.fileList.isRenaming)
        window.fieldEditor(true, for: nil)?.string = "halb getippt"
        try write("b.txt")
        waitFor(1) { !b.fileList.isRenaming }
        XCTAssertTrue(b.fileList.isRenaming)
        XCTAssertEqual(b.fileList.items.map(\.name), ["a.txt"])
        window.fieldEditor(true, for: nil)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        waitFor { b.fileList.items.count == 2 }
        XCTAssertEqual(b.fileList.items.map(\.name), ["a.txt", "b.txt"])
    }

    /// Während ständig Dateien dazukommen, muss die Liste mitlaufen und am Ende vollständig sein.
    func testListFollowsContinuousChanges() throws {
        try write("start")
        let (b, _) = openBrowser()
        defer { b.tearDown() }
        var n = 0
        var seenDuring = 0
        let end = Date().addingTimeInterval(1.5)
        while Date() < end {
            n += 1
            try write("f\(n)")
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            seenDuring = max(seenDuring, b.fileList.items.count)
        }
        XCTAssertGreaterThan(seenDuring, 5)
        // Lange Frist: Auf den Rechnern von GitHub stockt alles manchmal für Sekunden, etwa wenn ein anderer Test
        // ein Laufwerk anschließt. Eine verlorene Aktualisierung fällt trotzdem auf, sie käme auch später nicht.
        let waited = Date()
        waitFor(30) { b.fileList.items.count == n + 1 }
        XCTAssertEqual(b.fileList.items.count, n + 1, "nach \(Int(Date().timeIntervalSince(waited))) s, während der Änderungen \(seenDuring)")
    }

    // MARK: Spalten

    func testColumnsAreSharedAndSaved() throws {
        let a = FileListController(), b = FileListController()
        _ = a.view; _ = b.view
        func visible(_ l: FileListController) -> [String] { l.table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue) }
        XCTAssertEqual(visible(a), ["name", "modified", "type", "size"])
        let item = NSMenuItem()
        item.representedObject = "created"
        a.toggleColumn(item)
        waitFor { visible(b).contains("created") }
        XCTAssertEqual(visible(a), ["name", "modified", "created", "type", "size"])
        XCTAssertEqual(visible(b), visible(a))
        // Verschieben und Breite ändern wie mit der Maus
        a.table.moveColumn(a.table.column(withIdentifier: FileColumn.size.identifier), toColumn: 0)
        a.table.tableColumn(withIdentifier: FileColumn.name.identifier)!.width = 222
        waitFor { visible(b).first == "size" }
        XCTAssertEqual(visible(b), ["size", "name", "modified", "created", "type"])
        XCTAssertEqual(b.table.tableColumn(withIdentifier: FileColumn.name.identifier)!.width, 222)
        // "Ordner" steht bei Suchergebnissen neben dem Namen und wird nicht mitgespeichert.
        a.isSearchResults = true
        XCTAssertEqual(visible(a), ["size", "name", "folder", "modified", "created", "type"])
        a.isSearchResults = false
        waitFor(0.5) { false }
        XCTAssertEqual(Preferences.columns.map(\.column.rawValue).prefix(3), ["size", "name", "modified"])
        let c = FileListController()
        _ = c.view
        XCTAssertEqual(visible(c), ["size", "name", "modified", "created", "type"])
    }

    func testColumnStateRepairsSavedData() {
        let r = ColumnState.complete([.init(column: .size, width: 3, visible: true), .init(column: .name, width: 100, visible: false),
                                      .init(column: .size, width: 80, visible: false), .init(column: .folder, width: 80, visible: true)])
        XCTAssertEqual(r.map(\.column), [.size, .name, .modified, .created, .type, .ext])
        XCTAssertEqual(r[0].width, 50)
        XCTAssertTrue(r[1].visible)
    }

    // MARK: Geschützte Ordner

    func testNoUnaskedReadingOfProtectedFolders() {
        let before = Privacy.hasFullDiskAccess
        defer { Privacy.hasFullDiskAccess = before }
        func asks(_ path: String) -> Bool { Privacy.wouldAsk(toMeasure: URL(fileURLWithPath: path), home: "/Users/x") }
        let protected = ["/", "/Users", "/Users/x", "/Users/x/Documents", "/Users/x/Downloads", "/Users/x/Desktop", "/Users/x/Pictures",
                         "/Users/x/Music", "/Users/x/Library", "/Users/x/Library/Containers", "/Users/x/Music/Music", "/Volumes",
                         "/Users/x/Pictures/Fotos.photoslibrary"]
        let free = ["/Applications", "/Users/x/Projekte", "/Users/x/Documents/Arbeit", "/Users/x/Downloads/entpackt",
                    "/Volumes/Stick/Ordner", "/Users/x/DocumentsAlt", "/Users/xy/Documents"]
        Privacy.hasFullDiskAccess = false
        for p in protected { XCTAssertTrue(asks(p), p) }
        for p in free { XCTAssertFalse(asks(p), p) }
        Privacy.hasFullDiskAccess = true
        for p in protected + free { XCTAssertFalse(asks(p), p) }
    }

    // MARK: Einstellungen

    func testHidingExtensionsKeepsRealNameForRename() throws {
        for n in ["b.txt", "a.unbekannt9", ".punkt", "c"] { try write(n) }
        try fm.createDirectory(at: root.appendingPathComponent("v1.2"), withIntermediateDirectories: true)
        let (b, window) = openBrowser()
        defer { b.tearDown() }
        Preferences.showExtensions = false
        XCTAssertEqual(b.fileList.items.map(\.displayName), ["v1.2", "a.unbekannt9", "b", "c"])
        b.fileList.beginRename(root.appendingPathComponent("b.txt"))
        XCTAssertEqual(window.fieldEditor(true, for: nil)?.string, "b.txt")
    }

    func testStartFolderFallsBackToHome() {
        let home = fm.homeDirectoryForCurrentUser.path
        XCTAssertEqual(Preferences.startFolder.path, home)
        Preferences.startFolder = root
        XCTAssertEqual(Preferences.startFolder.path, root.path)
        Preferences.startFolder = root.appendingPathComponent("gibt-es-nicht")
        XCTAssertEqual(Preferences.startFolder.path, home)
    }

    func testSettingsWindowFollowsPreferences() {
        let content = SettingsWindowController.shared.window!.contentView!
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let box = all(content).compactMap { $0 as? NSButton }.first { $0.title == "Dateiendungen" }!
        Preferences.showExtensions = false
        waitFor { box.state == .off }
        XCTAssertEqual(box.state, .off)
        box.performClick(nil)
        XCTAssertTrue(Preferences.showExtensions)
        let popups = all(content).compactMap { $0 as? NSPopUpButton }
        popups[0].selectItem(at: 1)
        popups[0].sendAction(popups[0].action, to: popups[0].target)
        XCTAssertFalse(Preferences.restoresSession)
    }
}
