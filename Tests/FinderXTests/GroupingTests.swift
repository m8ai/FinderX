import AppKit
import XCTest
@testable import FinderX

final class GroupingTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private let list = FileListController()
    private var window: NSWindow!

    override func setUpWithError() throws {
        _ = NSApplication.shared
        useTestPreferences()
        root = try makeTestFolder()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        window.setContentSize(NSSize(width: 900, height: 600))
    }

    override func tearDown() { window.contentViewController = nil }

    private func write(_ name: String, size: Int = 1, daysAgo: Double = 0) throws {
        let u = root.appendingPathComponent(name)
        try Data(count: size).write(to: u)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86400)], ofItemAtPath: u.path)
    }

    private func fill() throws {
        for i in 0..<30 { try write("datei \(i).\(["txt", "pdf", "swift"][i % 3])", size: [0, 500, 50_000][i % 3], daysAgo: Double(i * 20)) }
        for d in ["Ordner 1", "Ordner 2"] { try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
        list.setItems(try FileItem.load(directory: root, showHidden: false))
    }

    func testDateGroups() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        calendar.firstWeekday = 2
        func day(_ s: String) -> Date {
            let f = DateFormatter()
            f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.date(from: s)!
        }
        // Donnerstag, 23. Juli 2026
        let expected = [("2026-07-23 00:00", "Heute"), ("2026-07-24 09:00", "Heute"), ("2026-07-22 23:59", "Gestern"),
                        ("2026-07-20 00:00", "Anfang dieser Woche"), ("2026-07-19 23:59", "Letzte Woche"),
                        ("2026-07-12 12:00", "Anfang dieses Monats"), ("2026-06-30 12:00", "Letzter Monat"),
                        ("2026-05-31 12:00", "Anfang dieses Jahres"), ("2025-12-31 23:59", "Vor langer Zeit")]
        for (i, e) in expected.enumerated() {
            try write("\(i)")
            try fm.setAttributes([.modificationDate: day(e.0)], ofItemAtPath: root.appendingPathComponent("\(i)").path)
        }
        let items = try FileItem.load(directory: root, showHidden: false)
        let groups = Grouping.modified.split(items, sortKey: .name, ascending: true, now: day("2026-07-23 15:00"), calendar: calendar)
        for (i, e) in expected.enumerated() {
            XCTAssertEqual(groups.first { $0.items.contains { $0.name == "\(i)" } }?.title, e.1, e.0)
        }
        XCTAssertEqual(groups.map(\.title).first, "Heute")
        XCTAssertEqual(groups.map(\.title).last, "Vor langer Zeit")
        let oldFirst = Grouping.modified.split(items, sortKey: .modified, ascending: true, now: day("2026-07-23 15:00"), calendar: calendar)
        XCTAssertEqual(oldFirst.map(\.title), groups.map(\.title).reversed())
    }

    func testSizeGroups() throws {
        try fill()
        list.setGrouping(.size)
        XCTAssertEqual(list.groups.map(\.label), ["Ordner (2)", "Klein (16 KB – 1 MB) (10)", "Winzig (0 – 16 KB) (10)", "Leer (0 KB) (10)"])
        list.setSort(.size, ascending: true)
        XCTAssertEqual(list.groups.map(\.title), ["Ordner", "Leer (0 KB)", "Winzig (0 – 16 KB)", "Klein (16 KB – 1 MB)"])
    }

    /// Zeilen, Gruppen und Einträge müssen in jeder Ansicht zusammenpassen, sonst trifft ein Befehl die falsche Datei.
    func testEveryRowMapsToItsItem() throws {
        try fill()
        for grouping in Grouping.allCases {
            list.setGrouping(grouping)
            for filter in ["", "1", "gibt es nicht", ""] {
                list.filter = filter
                XCTAssertEqual(list.groups.isEmpty, grouping == .none || list.items.isEmpty)
                XCTAssertEqual(list.groups.flatMap { Array($0.range) }, grouping == .none ? [] : Array(list.items.indices))
                for mode in ViewMode.allCases {
                    list.setMode(mode)
                    let context = "\(grouping) \(mode) '\(filter)'"
                    let rows = list.items.count + list.groups.count
                    if mode == .details {
                        XCTAssertEqual(list.table.numberOfRows, rows, context)
                        XCTAssertEqual((0..<rows).compactMap(list.index(ofRow:)), Array(list.items.indices), context)
                        XCTAssertEqual((0..<rows).compactMap(list.group(atRow:)), Array(list.groups.indices), context)
                        XCTAssertNil(list.index(ofRow: rows)); XCTAssertNil(list.index(ofRow: -1)); XCTAssertNil(list.group(atRow: rows))
                    } else {
                        let paths = (0..<list.collection.numberOfSections).flatMap { s in
                            (0..<list.collection.numberOfItems(inSection: s)).map { IndexPath(item: $0, section: s) }
                        }
                        XCTAssertEqual(paths.compactMap(list.index(of:)), Array(list.items.indices), context)
                        XCTAssertEqual(list.items.indices.map(list.path(of:)), paths, context)
                    }
                    for i in list.items.indices {
                        XCTAssertEqual(list.index(ofRow: list.row(of: i)), i, context)
                        list.setSelection([i])
                        XCTAssertEqual(list.selectedIndexes, [i], context)
                        XCTAssertTrue(list.selectedItems.first === list.items[i], context)
                    }
                    window.contentView?.layoutSubtreeIfNeeded()
                }
            }
        }
    }

    func testCellsShowTheRightFile() throws {
        try fill()
        list.setGrouping(.type)
        let name = list.table.column(withIdentifier: FileColumn.name.identifier)
        for i in list.items.indices {
            let cell = list.table.view(atColumn: name, row: list.row(of: i), makeIfNecessary: true) as? NSTableCellView
            XCTAssertEqual(cell?.textField?.stringValue, list.items[i].displayName)
            XCTAssertEqual((list.tableView(list.table, pasteboardWriterForRow: list.row(of: i)) as? NSURL)?.path, list.items[i].url.path)
        }
        XCTAssertNil(list.tableView(list.table, pasteboardWriterForRow: 0)) // Überschrift
        XCTAssertFalse(list.tableView(list.table, shouldSelectRow: 0))
        list.selectAllItems()
        XCTAssertEqual(list.selectedItems.count, list.items.count)
        list.selectGroup(1)
        XCTAssertEqual(list.selectedIndexes, IndexSet(integersIn: list.groups[1].range))
        list.beginRename(list.items[5].url)
        XCTAssertTrue(list.isRenaming)
        XCTAssertEqual((window.firstResponder as? NSTextView)?.string, list.items[5].name)
    }

    func testChangesKeepSelectionAndGroups() throws {
        try fill()
        for mode in [ViewMode.details, .large, .list] {
            list.setMode(mode)
            list.setGrouping(.type)
            let url = root.appendingPathComponent("datei 7.pdf")
            list.select([url])
            try write("neu \(mode).zzz9")
            var items = try FileItem.load(directory: root, showHidden: false, reusing: list.items)
            list.setItems(items, keepSelection: true)
            XCTAssertEqual(list.selectedURLs.map(\.lastPathComponent), ["datei 7.pdf"], "\(mode)")
            XCTAssertEqual(list.items.count, items.count)
            try fm.removeItem(at: root.appendingPathComponent("neu \(mode).zzz9"))
            items = try FileItem.load(directory: root, showHidden: false, reusing: list.items)
            list.setItems(items, keepSelection: true)
            XCTAssertEqual(list.groups.map(\.range.count).reduce(0, +), items.count)
            list.setGrouping(.none)
            XCTAssertEqual(list.selectedURLs.map(\.lastPathComponent), ["datei 7.pdf"], "\(mode)")
        }
    }

    func testGroupingIsRememberedPerFolder() {
        let other = root.appendingPathComponent("x")
        Preferences.setGrouping(.modified, for: root)
        XCTAssertEqual(Preferences.grouping(for: root), .modified)
        XCTAssertEqual(Preferences.grouping(for: other), .none)
        Preferences.setGrouping(.none, for: root)
        XCTAssertEqual(Preferences.grouping(for: root), .none)
    }

    // MARK: Konfliktdialog

    func testComparison() {
        let now = Date()
        func compare(_ a: Double, _ sa: Int64?, _ b: Double, _ sb: Int64?) -> ConflictComparison {
            ConflictComparison(existingDate: now.addingTimeInterval(a), existingSize: sa, newDate: now.addingTimeInterval(b), newSize: sb)
        }
        XCTAssertEqual(compare(0, 1, -60, 2).newer, .existing)
        XCTAssertEqual(compare(0, 1, -60, 2).larger, .new)
        XCTAssertTrue(compare(0, 1, -60, 2).summary!.contains("vorhandene Element ist neuer"))
        XCTAssertEqual(compare(-60, 5, 0, 2).newer, .new)
        let same = compare(0, 5, 1.5, 5)
        XCTAssertTrue(same.sameDate && same.sameSize && same.newer == nil && same.larger == nil)
        XCTAssertNil(compare(0, nil, 0, 5).larger)
        XCTAssertFalse(compare(0, nil, 0, nil).sameSize)
    }

    func testConflictViewShowsBothFiles() throws {
        try fm.createDirectory(at: root.appendingPathComponent("alt/o"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("neu/o"), withIntermediateDirectories: true)
        try write("alt/a.txt", size: 2000, daysAgo: 3)
        try write("neu/a.txt", size: 9000)
        let view = ConflictView(existing: root.appendingPathComponent("alt/a.txt"), new: root.appendingPathComponent("neu/a.txt"))
        XCTAssertEqual(view.texts.map { $0.contains("neuer") }, [false, false, true, false])
        XCTAssertEqual(view.texts.map { $0.contains("größer") }, [false, false, false, true])
        XCTAssertGreaterThan(view.frame.width, 400)
        XCTAssertGreaterThan(view.frame.height, 150)
        // Ordnergrößen kommen nach.
        try write("neu/o/x", size: 5000)
        let folders = ConflictView(existing: root.appendingPathComponent("alt/o"), new: root.appendingPathComponent("neu/o"))
        waitFor { folders.texts[3].contains("größer") }
        XCTAssertTrue(folders.texts[3].contains("größer"), folders.texts.description)
    }
}
