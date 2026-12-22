import AppKit
import XCTest
@testable import FinderX

/// Prüft die Dateioperationen an echten Dateien in einem Wegwerf-Ordner.
/// Der Papierkorb wird durch einen Testordner ersetzt, Dialoge durch feste Antworten.
final class FileOpsTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var trashDir: URL!
    private var errors: [String] = []
    private var conflictAnswer: (FileOps.Conflict, Bool) = (.skip, false)
    private var conflictCount = 0

    override func setUpWithError() throws {
        _ = NSApplication.shared
        root = fm.temporaryDirectory.appendingPathComponent("FinderXTests-\(UUID().uuidString)")
        trashDir = root.appendingPathComponent("Papierkorb")
        try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
        errors = []
        conflictCount = 0
        conflictAnswer = (.skip, false)
        FileOps.reportError = { [unowned self] in errors.append($0) }
        FileOps.resolveConflict = { [unowned self] _, _ in conflictCount += 1; return conflictAnswer }
        FileOps.moveToTrash = { [trashDir, fm] url in
            let dst = trashDir!.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try fm.moveItem(at: url, to: dst)
            return dst
        }
        FileUndoManager.shared.removeAllActions()
    }

    override func tearDownWithError() throws {
        FileUndoManager.shared.removeAllActions()
        // Rechte zurücksetzen, damit sich alles löschen lässt.
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let u as URL in e { chmod(u.path, 0o755) }
        }
        try fm.removeItem(at: root)
    }

    // MARK: Hilfen

    private func dir(_ path: String, in base: URL? = nil) throws -> URL {
        let u = (base ?? root).appendingPathComponent(path, isDirectory: true)
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @discardableResult
    private func file(_ path: String, _ text: String, in base: URL? = nil) throws -> URL {
        let u = (base ?? root).appendingPathComponent(path)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
        return u
    }

    private func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    private func exists(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }
    private func names(_ url: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }

    @discardableResult
    private func transfer(_ sources: [URL], into dir: URL, move: Bool) -> [URL] {
        let done = expectation(description: "transfer")
        var result: [URL] = []
        FileOps.transfer(sources, into: dir, move: move, window: nil) { result = $0; done.fulfill() }
        wait(for: [done], timeout: 60)
        return result
    }

    /// Führt `body` mit einem kleinen eingehängten Laufwerk aus (für Vorgänge zwischen Laufwerken).
    private func withVolume(megabytes: Int, _ body: (URL) throws -> Void) throws {
        let image = root.appendingPathComponent("vol.dmg")
        let mount = root.appendingPathComponent("mnt")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["create", "-size", "\(megabytes)m", "-fs", "HFS+", "-volname", "FXTest", image.path])
        try run("/usr/bin/hdiutil", ["attach", image.path, "-mountpoint", mount.path, "-nobrowse"])
        defer { try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
        try body(mount)
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw NSError(domain: tool, code: Int(p.terminationStatus)) }
    }

    // MARK: Kopieren und Verschieben

    func testCopyKeepsSourceAndCopiesTree() throws {
        let src = try dir("quelle/ordner")
        try file("a.txt", "A", in: src)
        try file("tief/b.txt", "B", in: src)
        let dst = try dir("ziel")
        transfer([src], into: dst, move: false)
        XCTAssertEqual(text(dst.appendingPathComponent("ordner/tief/b.txt")), "B")
        XCTAssertEqual(text(src.appendingPathComponent("a.txt")), "A")
        XCTAssertEqual(errors, [])
    }

    func testCopyIntoSameFolderMakesKopie() throws {
        let f = try file("d/a.txt", "A")
        transfer([f], into: f.deletingLastPathComponent(), move: false)
        transfer([f], into: f.deletingLastPathComponent(), move: false)
        XCTAssertEqual(names(root.appendingPathComponent("d")), ["a - Kopie (2).txt", "a - Kopie.txt", "a.txt"])
    }

    func testMoveUndoRedo() throws {
        let f = try file("a.txt", "A")
        let dst = try dir("ziel")
        let moved = dst.appendingPathComponent("a.txt")
        transfer([f], into: dst, move: true)
        XCTAssertFalse(exists(f)); XCTAssertTrue(exists(moved))
        FileUndoManager.shared.undo()
        XCTAssertTrue(exists(f)); XCTAssertFalse(exists(moved))
        FileUndoManager.shared.redo()
        XCTAssertFalse(exists(f)); XCTAssertTrue(exists(moved))
    }

    func testConflictSkipAndKeepBoth() throws {
        let f = try file("a.txt", "neu")
        let dst = try dir("ziel")
        try file("a.txt", "alt", in: dst)
        transfer([f], into: dst, move: true)
        XCTAssertEqual(text(dst.appendingPathComponent("a.txt")), "alt")
        XCTAssertEqual(text(f), "neu")
        conflictAnswer = (.keepBoth, false)
        transfer([f], into: dst, move: true)
        XCTAssertEqual(text(dst.appendingPathComponent("a.txt")), "alt")
        XCTAssertEqual(text(dst.appendingPathComponent("a (2).txt")), "neu")
    }

    func testApplyToAllAsksOnce() throws {
        let a = try file("a.txt", "a"), b = try file("b.txt", "b")
        let dst = try dir("ziel")
        try file("a.txt", "x", in: dst); try file("b.txt", "x", in: dst)
        conflictAnswer = (.replace, true)
        transfer([a, b], into: dst, move: false)
        XCTAssertEqual(conflictCount, 1)
        XCTAssertEqual(text(dst.appendingPathComponent("b.txt")), "b")
    }

    func testUndoOfReplaceBringsOldFileBack() throws {
        let f = try file("a.txt", "neu")
        let dst = try dir("ziel")
        let target = try file("a.txt", "alt", in: dst)
        conflictAnswer = (.replace, false)
        transfer([f], into: dst, move: true)
        XCTAssertEqual(text(target), "neu")
        FileUndoManager.shared.undo()
        XCTAssertEqual(text(f), "neu")
        XCTAssertEqual(text(target), "alt")
        FileUndoManager.shared.redo()
        XCTAssertEqual(text(target), "neu")
        XCTAssertFalse(exists(f))
    }

    /// Schlägt das Ersetzen fehl, muss die alte Datei wieder an ihrem Platz liegen.
    /// (Über ein zweites Laufwerk, damit wirklich kopiert statt geklont wird.)
    func testFailedReplaceRestoresOldFile() throws {
        let f = try file("a.txt", "neu")
        chmod(f.path, 0)
        conflictAnswer = (.replace, false)
        try withVolume(megabytes: 10) { vol in
            let t = try file("a.txt", "alt", in: vol)
            transfer([f], into: vol, move: false)
            XCTAssertEqual(text(t), "alt")
            XCTAssertFalse(errors.isEmpty)
        }
    }

    func testUndoOfCopyWithReplace() throws {
        let f = try file("a.txt", "neu")
        let dst = try dir("ziel")
        let target = try file("a.txt", "alt", in: dst)
        conflictAnswer = (.replace, false)
        transfer([f], into: dst, move: false)
        FileUndoManager.shared.undo()
        XCTAssertEqual(text(target), "alt")
        FileUndoManager.shared.redo()
        XCTAssertEqual(text(target), "neu")
        XCTAssertEqual(text(f), "neu")
        XCTAssertEqual(errors, [])
    }

    /// Beim Kopieren wird eine unlesbare Datei ausgelassen und gemeldet, der Rest kommt an.
    func testCopySkipsAndReportsUnreadableFile() throws {
        try withVolume(megabytes: 20) { vol in
            let src = try dir("ordner")
            for n in ["a", "c"] { try file(n, n, in: src) }
            let locked = try file("b", "b", in: src)
            chmod(locked.path, 0)
            transfer([src], into: vol, move: false)
            XCTAssertEqual(names(vol.appendingPathComponent("ordner")), ["a", "c"])
            XCTAssertEqual(errors.count, 1)
            XCTAssertTrue(errors.first?.contains("ordner/b") ?? false)
        }
    }

    /// Dieselbe Datei über einen Symlink-Ordner auf sich selbst "ersetzen".
    func testReplaceItselfThroughSymlink() throws {
        let f = try file("d/a.txt", "A")
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: f.deletingLastPathComponent())
        conflictAnswer = (.replace, false)
        transfer([f], into: link, move: true)
        XCTAssertEqual(text(f), "A")
        XCTAssertEqual(names(trashDir), [])
    }

    /// Zwei gleichnamige Dateien aus verschiedenen Ordnern (z. B. aus Suchergebnissen).
    func testSameNameFromDifferentFolders() throws {
        let a = try file("eins/a.txt", "1"), b = try file("zwei/a.txt", "2")
        let dst = try dir("ziel")
        conflictAnswer = (.keepBoth, true)
        transfer([a, b], into: dst, move: false)
        XCTAssertEqual(Set(names(dst).compactMap { text(dst.appendingPathComponent($0)) }), ["1", "2"])
        XCTAssertEqual(errors, [])
    }

    /// "x/foo/foo" nach "x" mit "Ersetzen": das Ziel enthält die Quelle und darf nicht weggeräumt werden.
    func testReplaceOwnParentIsRefused() throws {
        let outer = try dir("x/foo")
        let inner = try dir("x/foo/foo")
        try file("wichtig.txt", "W", in: inner)
        conflictAnswer = (.replace, false)
        transfer([inner], into: root.appendingPathComponent("x"), move: true)
        XCTAssertEqual(text(outer.appendingPathComponent("foo/wichtig.txt")), "W")
        XCTAssertFalse(errors.isEmpty)
    }

    func testFolderIntoItselfIsRefusedEvenThroughSymlink() throws {
        let src = try dir("ordner")
        try file("a.txt", "A", in: src)
        let sub = try dir("unter", in: src)
        transfer([src], into: sub, move: true)
        XCTAssertEqual(errors.count, 1)
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: sub)
        transfer([src], into: link, move: false)
        XCTAssertEqual(errors.count, 2)
        XCTAssertEqual(names(sub), [])
    }

    func testSymlinkIsCopiedAsLink() throws {
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "/gibt/es/nicht")
        let dst = try dir("ziel")
        transfer([link], into: dst, move: false)
        XCTAssertEqual(try? fm.destinationOfSymbolicLink(atPath: dst.appendingPathComponent("link").path), "/gibt/es/nicht")
        XCTAssertEqual(errors, [])
    }

    // MARK: Zwischen Laufwerken

    func testMoveAcrossVolumes() throws {
        try withVolume(megabytes: 20) { vol in
            let src = try dir("ordner")
            try file("tief/a.txt", "A", in: src)
            transfer([src], into: vol, move: true)
            XCTAssertEqual(text(vol.appendingPathComponent("ordner/tief/a.txt")), "A")
            XCTAssertFalse(exists(src))
            FileUndoManager.shared.undo()
            XCTAssertEqual(text(src.appendingPathComponent("tief/a.txt")), "A")
            XCTAssertFalse(exists(vol.appendingPathComponent("ordner")))
        }
    }

    /// Lässt sich eine Datei nicht lesen, darf das Original auf keinen Fall gelöscht werden.
    func testMoveAcrossVolumesKeepsSourceWhenAFileIsUnreadable() throws {
        try withVolume(megabytes: 20) { vol in
            let src = try dir("ordner")
            try file("ok.txt", "ok", in: src)
            let locked = try file("gesperrt.txt", "geheim", in: src)
            chmod(locked.path, 0)
            transfer([src], into: vol, move: true)
            chmod(locked.path, 0o644)
            XCTAssertEqual(text(locked), "geheim")
            XCTAssertEqual(text(src.appendingPathComponent("ok.txt")), "ok")
            XCTAssertFalse(errors.isEmpty, "Der Fehler muss gemeldet werden")
        }
    }

    func testMoveToFullVolumeKeepsSource() throws {
        try withVolume(megabytes: 5) { vol in
            let src = try dir("ordner")
            for i in 0..<4 { try Data(repeating: 7, count: 3_000_000).write(to: src.appendingPathComponent("\(i).bin")) }
            transfer([src], into: vol, move: true)
            XCTAssertEqual(names(src), ["0.bin", "1.bin", "2.bin", "3.bin"])
            XCTAssertFalse(errors.isEmpty)
            XCTAssertFalse(exists(vol.appendingPathComponent("ordner")), "Halbe Kopie muss weg sein")
        }
    }

    // MARK: Löschen, Umbenennen, Namen

    func testTrashAndUndo() throws {
        let a = try file("a.txt", "A"), b = try file("b.txt", "B")
        let done = expectation(description: "trash")
        FileOps.trash([a, b], window: nil) { done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertFalse(exists(a)); XCTAssertFalse(exists(b))
        FileUndoManager.shared.undo()
        XCTAssertEqual(text(a), "A"); XCTAssertEqual(text(b), "B")
    }

    func testRename() throws {
        let f = try file("a.txt", "A")
        try file("b.txt", "B")
        XCTAssertNil(FileOps.rename(f, to: "b.txt", window: nil))
        XCTAssertNil(FileOps.rename(f, to: "x/y", window: nil))
        XCTAssertEqual(errors.count, 2)
        let upper = FileOps.rename(f, to: "A.txt", window: nil)
        XCTAssertEqual(upper?.lastPathComponent, "A.txt")
        XCTAssertTrue(names(root).contains("A.txt"))
        FileUndoManager.shared.undo()
        XCTAssertTrue(names(root).contains("a.txt"))
    }

    func testFolderWithDotKeepsWholeName() throws {
        let src = try dir("Projekt v1.2")
        transfer([src], into: root, move: false)
        XCTAssertTrue(exists(root.appendingPathComponent("Projekt v1.2 - Kopie")))
    }

    // MARK: ZIP

    private func zip(_ urls: [URL]) -> URL? {
        let done = expectation(description: "zip")
        var out: URL?
        FileOps.compress(urls, window: nil) { out = $0; done.fulfill() }
        wait(for: [done], timeout: 30)
        return out
    }

    private func unzip(_ url: URL) -> URL? {
        let done = expectation(description: "unzip")
        var out: URL?
        FileOps.extract(url, window: nil) { out = $0; done.fulfill() }
        wait(for: [done], timeout: 30)
        return out
    }

    /// Dateinamen, die mit "-" beginnen, dürfen nicht als Optionen gelten.
    func testZipRoundTripWithOddNames() throws {
        let d = try dir("z")
        let files = try ["-m", "Übung ä.txt", "a [1]*.txt", "normal.txt"].map { try file($0, "Inhalt " + $0, in: d) }
        let archive = try XCTUnwrap(zip(files))
        for f in files { XCTAssertTrue(exists(f), "\(f.lastPathComponent) fehlt nach dem Packen") }
        let out = try XCTUnwrap(unzip(archive))
        XCTAssertEqual(Set(names(out).map(\.precomposedStringWithCanonicalMapping)), ["-m", "Übung ä.txt", "a [1]*.txt", "normal.txt"])
        XCTAssertEqual(text(out.appendingPathComponent("-m")), "Inhalt -m")
    }

    func testBrokenZipReportsErrorAndLeavesNothing() throws {
        let bad = try file("kaputt.zip", "das ist kein zip")
        XCTAssertNil(unzip(bad))
        XCTAssertEqual(errors.count, 1)
        XCTAssertFalse(exists(root.appendingPathComponent("kaputt")))
    }

    // MARK: Ordnergröße

    func testMeasure() throws {
        let d = try dir("m")
        try file("a", "12345", in: d); try file(".versteckt", "123", in: d); try file("u/b", "12", in: d)
        let r = try XCTUnwrap(FolderSizeCalculator.measure(d, token: nil))
        XCTAssertEqual(r.size, 10); XCTAssertEqual(r.files, 3); XCTAssertEqual(r.folders, 1)
    }
}
