import AppKit
import XCTest
@testable import FinderX

/// Markierung im Navigationsbereich, vor allem bei angehefteten Ordnern, die der Baum nicht zeigt (z. B. OneDrive).
final class SidebarTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        _ = NSApplication.shared
        useTestPreferences()
        root = fm.temporaryDirectory.appendingPathComponent("FinderXTests-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: cloud.appendingPathComponent("Fahrrad/Cube"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    /// Wie bei macOS: Der Cloud-Ordner liegt in einem ausgeblendeten Ordner und hat einen Umlaut im Namen.
    private var cloud: URL { root.appendingPathComponent(".Library/OneDrive-Persönlich") }

    private func sidebar() -> SidebarController {
        let s = SidebarController()
        _ = s.view
        return s
    }

    /// Titel vom Bereich bis zur markierten Zeile
    private func selection(_ s: SidebarController) -> [String] {
        var titles: [String] = []
        var node = s.outline.selectedRow < 0 ? nil : s.outline.item(atRow: s.outline.selectedRow) as? SidebarNode
        while let n = node {
            titles.insert(n.title, at: 0)
            node = s.outline.parent(forItem: n) as? SidebarNode
        }
        return titles
    }

    func testStaysUnderPinnedFolderOutsideTheTree() {
        Preferences.pinnedFolders = [cloud]
        let s = sidebar()
        s.reveal(cloud)
        XCTAssertEqual(selection(s), ["Schnellzugriff", "OneDrive-Persönlich"])
        s.reveal(cloud.appendingPathComponent("Fahrrad/Cube"))
        XCTAssertEqual(selection(s), ["Schnellzugriff", "OneDrive-Persönlich", "Fahrrad", "Cube"])
        s.reload()
        s.reveal(cloud.appendingPathComponent("Fahrrad"))
        XCTAssertEqual(selection(s), ["Schnellzugriff", "OneDrive-Persönlich", "Fahrrad"])
        // Auch ohne vorherige Markierung, z. B. nach dem Neustart
        let fresh = sidebar()
        fresh.reveal(cloud.appendingPathComponent("Fahrrad"))
        XCTAssertEqual(selection(fresh), ["Schnellzugriff", "OneDrive-Persönlich", "Fahrrad"])
    }

    /// War der Ordner beim Start nicht erreichbar, fehlt der gemerkten URL der Schrägstrich am Ende.
    func testFindsPinnedFolderRegardlessOfSpelling() throws {
        let later = root.appendingPathComponent("später")
        Preferences.pinnedFolders = [later]
        let s = sidebar()
        s.reveal(root)
        try fm.createDirectory(at: later, withIntermediateDirectories: true)
        s.reveal(URL(fileURLWithPath: later.path.decomposedStringWithCanonicalMapping, isDirectory: true))
        XCTAssertEqual(selection(s), ["Schnellzugriff", "später"])
    }

    /// Ordner, die der Baum zeigen kann: Es bleibt bei der Stelle, von der man kommt.
    func testKeepsToTheBranchTheUserIsIn() throws {
        let apps = URL(fileURLWithPath: "/System/Library")
        Preferences.pinnedFolders = [apps]
        let s = sidebar()
        s.reveal(apps.appendingPathComponent("Fonts"))
        XCTAssertEqual(selection(s).first, "Dieser Mac")
        s.reveal(apps)
        XCTAssertEqual(selection(s).first, "Schnellzugriff")
        s.reveal(apps.appendingPathComponent("Fonts"))
        XCTAssertEqual(selection(s).first, "Schnellzugriff")
        // Im Baum angeklickt: nicht zum gleichnamigen Eintrag im Schnellzugriff springen
        let row = try XCTUnwrap((0..<s.outline.numberOfRows).last { (s.outline.item(atRow: $0) as? SidebarNode)?.path == apps.path })
        s.outline.selectRowIndexes([row], byExtendingSelection: false)
        s.reveal(apps)
        XCTAssertEqual(s.outline.selectedRow, row)
        XCTAssertEqual(selection(s).first, "Dieser Mac")
        s.reload()
        XCTAssertEqual(selection(s).first, "Dieser Mac")
    }
}
