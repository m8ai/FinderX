import AppKit
import XCTest
@testable import FinderX

/// Papierkorb mit einem nachgebauten Ordner; der echte wird nie berührt.
final class TrashTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var errors: [String] = []
    private var questions: [String] = []
    private var allowDeletion = true
    private var conflictAnswer: FileOps.Conflict = .skip

    override func setUpWithError() throws {
        _ = NSApplication.shared
        useTestPreferences()
        root = try makeTestFolder()
        for d in ["Korb", "docs", "volume/.Trashes/\(getuid())"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        let (home, volumes) = (Trash.home, Trash.volumes)
        let (trash, report, confirm, conflict) = (FileOps.moveToTrash, FileOps.reportError, FileOps.confirmDeletion, FileOps.resolveConflict)
        addTeardownBlock {
            (Trash.home, Trash.volumes) = (home, volumes)
            (FileOps.moveToTrash, FileOps.reportError, FileOps.confirmDeletion, FileOps.resolveConflict) = (trash, report, confirm, conflict)
        }
        Trash.home = root.appendingPathComponent("Korb", isDirectory: true)
        Trash.volumes = { [root] in [root!.appendingPathComponent("volume", isDirectory: true)] }
        FileOps.moveToTrash = { [fm] url in
            let dst = FileOps.availableURL(in: Trash.home, for: url)
            try fm.moveItem(at: url, to: dst)
            return dst
        }
        FileOps.reportError = { [unowned self] in errors.append($0) }
        FileOps.confirmDeletion = { [unowned self] title, info, _ in questions.append(title + " " + info); return allowDeletion }
        FileOps.resolveConflict = { [unowned self] _, _ in (conflictAnswer, false) }
        FileUndoManager.shared.removeAllActions()
    }

    override func tearDown() { FileUndoManager.shared.removeAllActions() }

    @discardableResult
    private func write(_ path: String, _ text: String = "x") throws -> URL {
        let u = root.appendingPathComponent(path)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
        return u
    }

    private func text(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
    private func names(_ path: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(path).path)) ?? []).sorted() }

    private func trash(_ urls: [URL]) {
        let done = expectation(description: "trash")
        FileOps.trash(urls, window: nil) { done.fulfill() }
        wait(for: [done], timeout: 10)
    }

    private func openTrash(count: Int) -> BrowserViewController {
        let b = BrowserViewController(initialURL: Trash.home)
        _ = b.view
        waitFor { b.fileList.items.count == count }
        XCTAssertEqual(b.fileList.items.count, count)
        return b
    }

    func testDeletedFilesReturnToTheirFolder() throws {
        trash([try write("docs/a.txt", "eins"), try write("docs/tief/b.txt", "zwei")])
        try fm.removeItem(at: root.appendingPathComponent("docs/tief")) // Ordner gibt es nicht mehr
        let b = openTrash(count: 2)
        defer { b.tearDown() }
        XCTAssertTrue(b.isInTrash)
        XCTAssertEqual(b.fileList.items.map { $0.origin?.path }, [root.path + "/docs/a.txt", root.path + "/docs/tief/b.txt"])
        b.fileList.selectAllItems()
        b.restoreFromTrash(nil)
        waitFor { b.fileList.items.isEmpty }
        XCTAssertEqual(text("docs/a.txt"), "eins")
        XCTAssertEqual(text("docs/tief/b.txt"), "zwei")
        // Rückgängig legt sie wieder in den Papierkorb, mit bekanntem Ort.
        FileUndoManager.shared.undo()
        XCTAssertEqual(names("Korb"), ["a.txt", "b.txt"])
        XCTAssertEqual(try Trash.load(showHidden: false).compactMap(\.origin).count, 2)
        XCTAssertEqual(errors, [])
    }

    func testRestoreAsksWhenSomethingIsThere() throws {
        for (answer, expected) in [(FileOps.Conflict.skip, ["a.txt": "neu"]), (.keepBoth, ["a.txt": "neu", "a (2).txt": "alt"]),
                                   (.replace, ["a.txt": "alt"])] {
            conflictAnswer = answer
            trash([try write("docs/a.txt", "alt")])
            try write("docs/a.txt", "neu")
            let item = try XCTUnwrap(try Trash.load(showHidden: false).first)
            let done = expectation(description: "restore")
            FileOps.restore([(item.url, try XCTUnwrap(item.origin))], window: nil) { _ in done.fulfill() }
            wait(for: [done], timeout: 10)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: names("docs").map { ($0, text("docs/" + $0)) }), expected, "\(answer)")
            if answer == .replace { XCTAssertEqual(names("Korb").compactMap { text("Korb/" + $0) }, ["neu"]) }
            for d in ["docs", "Korb"] { for n in names(d) { try fm.removeItem(at: root.appendingPathComponent(d + "/" + n)) } }
        }
        XCTAssertEqual(errors, [])
    }

    /// Eine andere Datei gleichen Namens darf nicht den gemerkten Ort der alten bekommen.
    func testRememberedPlaceBelongsToOneFile() throws {
        trash([try write("docs/a.txt")])
        XCTAssertNotNil(try Trash.load(showHidden: false).first?.origin)
        let other = try write("andere.txt")
        try fm.removeItem(at: root.appendingPathComponent("Korb/a.txt"))
        try fm.moveItem(at: other, to: root.appendingPathComponent("Korb/a.txt"))
        XCTAssertNil(try Trash.load(showHidden: false).first?.origin)
    }

    func testEmptyingAsksAndRemovesEverything() throws {
        try write("Korb/a.txt"); try write("Korb/.versteckt"); try write("Korb/ordner/b.txt"); try write("Korb/.DS_Store")
        try write("volume/.Trashes/\(getuid())/c.txt")
        let keep = try write("docs/bleibt.txt")
        let b = openTrash(count: 3)
        defer { b.tearDown() }
        allowDeletion = false
        b.emptyTrash(nil)
        XCTAssertTrue(questions[0].contains("4 Elemente"), questions[0])
        XCTAssertEqual(names("Korb").count, 4)
        allowDeletion = true
        b.emptyTrash(nil)
        waitFor { b.fileList.items.isEmpty }
        XCTAssertEqual(names("Korb"), [])
        XCTAssertEqual(names("volume/.Trashes/\(getuid())"), [])
        XCTAssertTrue(fm.fileExists(atPath: keep.path))
        XCTAssertEqual(errors, [])
    }

    func testDeleteKeyInTrashDeletesForGood() throws {
        try write("Korb/a.txt"); try write("Korb/b.txt")
        let b = openTrash(count: 2)
        defer { b.tearDown() }
        b.fileList.setSelection([0])
        allowDeletion = false
        b.moveToTrash(nil)
        XCTAssertEqual(names("Korb"), ["a.txt", "b.txt"])
        allowDeletion = true
        b.moveToTrash(nil)
        waitFor { b.fileList.items.count == 1 }
        XCTAssertEqual(names("Korb"), ["b.txt"])
        XCTAssertEqual(questions.count, 2)
    }

    func testNothingIsCreatedOrPastedInTrash() throws {
        try write("Korb/a.txt")
        let b = openTrash(count: 1)
        defer { b.tearDown() }
        b.newFolder(nil); b.newTextFile(nil)
        b.fileList.setSelection([0])
        b.compressSelection(nil); b.renameSelection(nil)
        XCTAssertFalse(b.fileList.isRenaming)
        let done = expectation(description: "transfer")
        FileOps.transfer([try write("docs/x.txt")], into: Trash.home, move: true, window: nil) { XCTAssertEqual($0, []); done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(names("Korb"), ["a.txt"])
        XCTAssertEqual(names("docs"), ["x.txt"])
    }

    /// Ohne Vollzugriff bleibt der Tab im Papierkorb und erklärt das dort, statt mit einem Dialog alles anzuhalten.
    func testMissingAccessIsExplainedInTheTab() throws {
        try write("Korb/a.txt"); try write("docs/b.txt")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: Trash.home.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Trash.home.path) }
        let b = BrowserViewController(initialURL: Trash.home)
        defer { b.tearDown() }
        _ = b.view
        waitFor { b.trashNotice != nil }
        XCTAssertNotNil(b.trashNotice)
        XCTAssertTrue(Trash.isRoot(b.currentURL))
        b.navigate(to: root.appendingPathComponent("docs"))
        waitFor { b.fileList.items.count == 1 }
        XCTAssertNil(b.trashNotice)
        b.goBack(nil)
        waitFor { b.trashNotice != nil }
        XCTAssertNotNil(b.trashNotice)
        // Mit Zugriff verschwindet der Hinweis beim Aktualisieren.
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Trash.home.path)
        b.reloadDirectory()
        waitFor { b.fileList.items.count == 1 }
        XCTAssertNil(b.trashNotice)
        XCTAssertEqual(b.fileList.items.map(\.name), ["a.txt"])
    }

    func testWhatCountsAsTrash() {
        let uid = getuid()
        XCTAssertTrue(Trash.isRoot(Trash.home))
        XCTAssertFalse(Trash.contains(Trash.home))
        XCTAssertTrue(Trash.contains(Trash.home.appendingPathComponent("x/y")))
        XCTAssertTrue(Trash.isRoot(URL(fileURLWithPath: "/Volumes/Stick/.Trashes/\(uid)")))
        XCTAssertTrue(Trash.contains(URL(fileURLWithPath: "/Volumes/Stick/.Trashes/\(uid)/a")))
        XCTAssertFalse(Trash.contains(root.appendingPathComponent("Korb2/a")))
        XCTAssertFalse(Trash.isRoot(root))
        XCTAssertEqual(Format.displayName(Trash.home), "Papierkorb")
    }

    // MARK: Ortsangaben des Finders

    /// Baut eine .DS_Store mit einem Verzweigungs- und zwei Blattblöcken.
    private func makeStore(_ records: [(file: String, kind: String, text: String)]) -> Data {
        // Mit festen Typen statt langer "+"-Ketten: Daran scheitert der Compiler auf GitHub.
        func join(_ parts: [UInt8]...) -> [UInt8] { Array(parts.joined()) }
        func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }
        func u32(_ n: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(n).bigEndian) { Array($0) } }
        func str(_ s: String) -> [UInt8] { join(u32(s.utf16.count), Array(s.data(using: .utf16BigEndian)!)) }
        func rec(_ r: (file: String, kind: String, text: String)) -> [UInt8] { join(str(r.file), ascii(r.kind), ascii("ustr"), str(r.text)) }
        func recs(_ r: ArraySlice<(file: String, kind: String, text: String)>) -> [UInt8] { r.flatMap { rec($0) } }
        let noise = join(str("a"), ascii("Iloc"), ascii("blob"), u32(3), [1, 2, 3],
                         str("a"), ascii("vSrn"), ascii("long"), u32(1),
                         str("a"), ascii("dscl"), ascii("bool"), [1])
        let half = records.count / 2
        let left = join(u32(0), u32(half + 3), noise, recs(records[..<half]))
        let right = join(u32(0), u32(records.count - half - 1), recs(records[(half + 1)...]))
        let branch = join(u32(4), u32(1), u32(3), rec(records[half])) // rechts Block 4, links Block 3
        var bytes = [UInt8](repeating: 0, count: 4 + 0x4000)
        func put(_ b: [UInt8], _ at: Int) { bytes.replaceSubrange(at + 4..<at + 4 + b.count, with: b) }
        bytes.replaceSubrange(0..<20, with: join(u32(1), ascii("Bud1"), u32(0x2000), u32(0x800), u32(0x2000)))
        put(u32(2), 0x20)                                                                        // Block 1: Wurzel ist Block 2
        put(branch, 0x400); put(left, 0x800); put(right, 0x1000)
        let addresses: [Int] = [0x2000 | 11, 0x20 | 5, 0x400 | 10, 0x800 | 11, 0x1000 | 11]
        let empty = [UInt8](repeating: 0, count: (256 - addresses.count) * 4)
        let table = join(addresses.flatMap { u32($0) }, empty)
        put(join(u32(addresses.count), u32(0), table, u32(1), [4], ascii("DSDB"), u32(1)), 0x2000)
        return Data(bytes)
    }

    private let records = [("a.txt", "ptbL", "Users/ich/Über uns/"), ("a.txt", "ptbN", "alt.txt"), ("b.txt", "ptbL", "/docs/"),
                           ("c 12-30.txt", "ptbL", ""), ("c 12-30.txt", "ptbN", "c.txt")]

    func testReadsPlacesWrittenByFinder() throws {
        let store = try XCTUnwrap(DSStore(makeStore(records)))
        XCTAssertEqual(store.origins, ["a.txt": .init(folder: "Users/ich/Über uns", name: "alt.txt"),
                                       "b.txt": .init(folder: "docs", name: "b.txt"),
                                       "c 12-30.txt": .init(folder: "", name: "c.txt")])
        // Laufwerk: Der Ort zählt ab dem Laufwerk, nicht ab "/".
        try write("volume/.Trashes/\(getuid())/b.txt")
        try makeStore(records).write(to: root.appendingPathComponent("volume/.Trashes/\(getuid())/.DS_Store"))
        XCTAssertEqual(try Trash.load(showHidden: false).first?.origin?.path, root.path + "/volume/docs/b.txt")
    }

    /// Beschädigte Dateien dürfen höchstens Orte kosten, nie abstürzen oder hängen.
    func testDamagedStoreIsHarmless() {
        let good = makeStore(records)
        XCTAssertNil(DSStore(Data()))
        for n in stride(from: 0, to: good.count, by: 97) { _ = DSStore(good.prefix(n)) }
        var random = SystemRandomNumberGenerator()
        let ranges: [Range<Int>] = [0..<40, 0x404..<0x480, 0x804..<0x900, 0x1004..<0x1080, 0x2004..<0x2030, 0x2400..<0x2420]
        let used: [Int] = ranges.flatMap { Array($0) }
        for _ in 0..<3000 {
            var d = good
            for _ in 0..<Int.random(in: 1...6, using: &random) { d[used.randomElement()!] = .random(in: 0...255, using: &random) }
            _ = DSStore(d)
        }
    }

    /// Gegenprobe mit einer Datei, die macOS selbst schreibt, auf einem kleinen Test-Laufwerk.
    func testReadsPlaceWrittenByMacOS() throws {
        let image = root.appendingPathComponent("t.dmg"), mount = root.appendingPathComponent("mnt")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        func hdiutil(_ args: [String]) throws -> Bool {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            return p.terminationStatus == 0
        }
        try XCTSkipUnless(try hdiutil(["create", "-size", "10m", "-fs", "HFS+", "-volname", "FXTrashTest", image.path])
                          && hdiutil(["attach", image.path, "-mountpoint", mount.path, "-nobrowse"]), "kein Test-Laufwerk")
        defer { _ = try? hdiutil(["detach", mount.path, "-force"]) }
        let file = try write("mnt/Mein Ordner/ä.txt")
        try fm.trashItem(at: file, resultingItemURL: nil)
        let store = mount.appendingPathComponent(".Trashes/\(getuid())/.DS_Store")
        waitFor(3) { DSStore(contentsOf: store)?.origins.isEmpty == false }
        let origins = DSStore(contentsOf: store)?.origins ?? [:]
        try XCTSkipIf(origins.isEmpty, "macOS hat hier keinen Ort festgehalten")
        XCTAssertEqual(origins.values.first?.folder, "Mein Ordner")
        XCTAssertEqual(origins.values.first?.name.precomposedStringWithCanonicalMapping, "ä.txt")
    }
}
