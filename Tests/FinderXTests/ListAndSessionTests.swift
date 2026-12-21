import AppKit
import XCTest
@testable import FinderX

final class ListAndSessionTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        _ = NSApplication.shared
        useTestPreferences()
        root = fm.temporaryDirectory.appendingPathComponent("FinderXTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func folder(_ name: String, bytes: Int) throws {
        let d = root.appendingPathComponent(name)
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        try Data(count: bytes).write(to: d.appendingPathComponent("x"))
    }

    private func wait(_ seconds: TimeInterval = 5, until condition: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// Ordnergrößen kommen nachträglich an; die Liste muss danach richtig sortiert sein.
    func testSortBySizeFollowsLateFolderSizes() throws {
        try folder("a-klein", bytes: 10)
        try folder("b-gross", bytes: 3000)
        try folder("c-mittel", bytes: 200)
        try folder("d.app", bytes: 500) // Paket: zählt als Datei, hat aber eine berechnete Größe
        try Data(count: 50).write(to: root.appendingPathComponent("datei"))
        let list = FileListController()
        _ = list.view
        list.setSort(.size, ascending: false)
        list.setItems(try FileItem.load(directory: root, showHidden: false))
        list.select([root.appendingPathComponent("c-mittel")])
        let expected = ["b-gross", "c-mittel", "a-klein", "d.app", "datei"]
        wait { list.items.map(\.name) == expected }
        XCTAssertEqual(list.items.map(\.name), expected)
        XCTAssertEqual(list.selectedItems.map(\.name), ["c-mittel"])
    }

    /// Navigiert ein Tab weg, müssen die Größen in anderen Tabs trotzdem ankommen.
    func testCancelInOneTabKeepsOtherTab() throws {
        try folder("a", bytes: 10)
        let url = root.appendingPathComponent("a")
        let tab1 = NSObject(), tab2 = NSObject()
        var got1: Int64?, got2: Int64?
        FolderSizeCalculator.shared.calculate(url, owner: tab1) { got1 = $0 }
        FolderSizeCalculator.shared.calculate(url, owner: tab2) { got2 = $0 }
        FolderSizeCalculator.shared.cancel(owner: tab1)
        wait { got2 != nil }
        XCTAssertNil(got1)
        XCTAssertEqual(got2, 10)
    }

    func testSessionDropsMissingFolders() {
        let s = Session(windows: [
            .init(tabs: ["/a", "/weg", "/b"], selected: 2, frame: ""),
            .init(tabs: ["/weg"], selected: 0, frame: ""),
            .init(tabs: ["/a", "/weg", "/b"], selected: 1, frame: ""),
            .init(tabs: ["/weg", "/b"], selected: 0, frame: ""),
        ])
        let r = s.onlyExisting { $0 != "/weg" }
        XCTAssertEqual(r.windows.map(\.tabs), [["/a", "/b"], ["/a", "/b"], ["/b"]])
        XCTAssertEqual(r.windows.map(\.selected), [1, 0, 0])
    }
}
