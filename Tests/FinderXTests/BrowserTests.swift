import AppKit
import XCTest
@testable import FinderX

/// Spielt die Befehle des Fensters durch (Kopieren, Ausschneiden, Einfügen, Löschen, Rückgängig),
/// also denselben Weg wie Menüband und Tastenkürzel, mit eigener Zwischenablage und eigenem Papierkorb.
final class BrowserTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var errors: [String] = []
    private var pasteboard: NSPasteboard!

    override func setUpWithError() throws {
        _ = NSApplication.shared
        useTestPreferences()
        root = fm.temporaryDirectory.appendingPathComponent("FinderXTests-\(UUID().uuidString)").resolvingSymlinksInPath()
        for d in ["a", "b", "Papierkorb"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try Data("eins".utf8).write(to: root.appendingPathComponent("a/1.txt"))
        try Data("zwei".utf8).write(to: root.appendingPathComponent("a/2.txt"))
        pasteboard = NSPasteboard.withUniqueName()
        FileClipboard.shared = FileClipboard(pasteboard: pasteboard)
        FileOps.reportError = { [unowned self] in errors.append($0) }
        FileOps.moveToTrash = { [root, fm] url in
            let dst = root!.appendingPathComponent("Papierkorb/" + url.lastPathComponent)
            try fm.moveItem(at: url, to: dst)
            return dst
        }
        FileUndoManager.shared.removeAllActions()
    }

    override func tearDownWithError() throws {
        FileUndoManager.shared.removeAllActions()
        pasteboard.releaseGlobally()
        try fm.removeItem(at: root)
    }

    private func wait(_ seconds: TimeInterval = 5, until condition: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private func names(_ dir: String) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(dir).path)) ?? []).sorted()
    }

    private func open(_ dir: String) -> BrowserViewController {
        let b = BrowserViewController(initialURL: root.appendingPathComponent(dir))
        _ = b.view
        let expected = names(dir)
        wait { b.fileList.items.map(\.name).sorted() == expected && !expected.isEmpty || expected.isEmpty && b.fileList.items.isEmpty }
        return b
    }

    private func shows(_ b: BrowserViewController, _ expected: [String]) {
        wait { b.fileList.items.map(\.name).sorted() == expected }
        XCTAssertEqual(b.fileList.items.map(\.name).sorted(), expected)
    }

    func testCopyPasteAndUndo() {
        let a = open("a"), b = open("b")
        defer { a.tearDown(); b.tearDown() }
        a.fileList.selectAllItems()
        a.copy(nil)
        b.paste(nil)
        shows(b, ["1.txt", "2.txt"])
        XCTAssertEqual(names("a"), ["1.txt", "2.txt"])
        FileUndoManager.shared.undo()
        XCTAssertEqual(names("b"), [])
        XCTAssertEqual(errors, [])
    }

    func testCutPasteAndUndo() {
        let a = open("a"), b = open("b")
        defer { a.tearDown(); b.tearDown() }
        a.fileList.select([root.appendingPathComponent("a/1.txt")])
        a.cut(nil)
        b.paste(nil)
        shows(b, ["1.txt"])
        shows(a, ["2.txt"]) // der andere Tab bemerkt es selbst
        XCTAssertFalse(FileClipboard.shared.isCut)
        FileUndoManager.shared.undo()
        XCTAssertEqual(names("a"), ["1.txt", "2.txt"])
    }

    func testTrashAndUndo() {
        let a = open("a")
        defer { a.tearDown() }
        a.fileList.select([root.appendingPathComponent("a/1.txt")])
        a.moveToTrash(nil)
        shows(a, ["2.txt"])
        XCTAssertEqual(names("Papierkorb"), ["1.txt"])
        FileUndoManager.shared.undo()
        shows(a, ["1.txt", "2.txt"])
    }

    /// Suchfeld mit Enter: Treffer aus Unterordnern samt Inhaltstreffern, danach zurück zum Ordner.
    func testSearchFieldFindsAndReturns() throws {
        let original = FolderSearch.spotlight
        defer { FolderSearch.spotlight = original }
        FolderSearch.spotlight = { expression, folder in
            expression.contains("kMDItemTextContent") ? [folder + "/b/inhalt.txt"] : []
        }
        try Data("x".utf8).write(to: root.appendingPathComponent("b/inhalt.txt"))
        let b = open("")
        defer { b.tearDown() }
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let field = all(b.view).compactMap { $0 as? NSSearchField }.first!
        field.stringValue = "1.t"
        field.sendAction(field.action, to: field.target)
        XCTAssertTrue(b.isSearching)
        shows(b, ["1.txt", "inhalt.txt"])
        waitFor { all(b.view).contains { ($0 as? NSTextField)?.stringValue == "Suche beendet · 1 nur im Inhalt gefunden" } }
        XCTAssertTrue(all(b.view).contains { ($0 as? NSTextField)?.stringValue == "Suche beendet · 1 nur im Inhalt gefunden" })
        Preferences.searchesContents = false
        field.sendAction(field.action, to: field.target)
        shows(b, ["1.txt"])
        field.stringValue = ""
        field.sendAction(field.action, to: field.target)
        XCTAssertFalse(b.isSearching)
        shows(b, ["Papierkorb", "a", "b"])
    }

    /// Bei langen Vorgängen erscheint das Fortschrittsfenster, Abbrechen kommt beim Vorgang an.
    func testProgressPanelAppearsAndCancels() {
        let progress = JobProgress()
        progress.setTotals(bytes: 1000, items: 2)
        progress.setCurrent(bytes: 450)
        let panel = ProgressPanel(title: "Test", progress: progress, parent: nil)
        panel.start(after: 0.05)
        XCTAssertFalse(panel.panel.isVisible)
        wait { panel.panel.isVisible }
        XCTAssertTrue(panel.panel.isVisible)
        let texts = panel.panel.contentView!.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(texts.contains { $0.hasPrefix("45 %") }, "\(texts)")
        panel.cancelPressed()
        XCTAssertTrue(progress.isCancelled)
        panel.finish()
        XCTAssertFalse(panel.panel.isVisible)
    }
}
