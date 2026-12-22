import AppKit

/// Der Papierkorb: der eigene im Benutzerordner und die der angeschlossenen Laufwerke, zusammen angezeigt.
enum Trash {
    // In Tests ersetzt, damit sie den echten Papierkorb nie berühren.
    static var home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    static var volumes: () -> [URL] = {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
            .filter { $0.path != "/" }
    }

    private static let volumeFolder = "/.Trashes/\(getuid())"

    /// Alle Papierkörbe mit dem Ordner, auf den sich die Ortsangaben von macOS beziehen.
    private static func roots() -> [(trash: URL, base: URL)] {
        [(home, URL(fileURLWithPath: "/"))]
            + volumes().map { ($0.appendingPathComponent(String(volumeFolder.dropFirst()), isDirectory: true), $0) }
                .filter { Session.isFolder($0.0.path) }
    }

    /// Ist das der Papierkorb selbst?
    static func isRoot(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path == home.standardizedFileURL.path || path.hasSuffix(volumeFolder)
    }

    /// Liegt das Element in einem Papierkorb (auch tiefer in einem gelöschten Ordner)?
    static func contains(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.hasPrefix(home.standardizedFileURL.path + "/") || path.contains(volumeFolder + "/")
    }

    /// Eine Schreibweise je Pfad (/private/var und /var sind derselbe Ort).
    private static func key(_ url: URL) -> String { url.standardizedFileURL.path }

    // MARK: Inhalt

    /// Einträge aller Papierkörbe mit ihrem ursprünglichen Ort. Für Hintergrund-Threads.
    static func load(showHidden: Bool, reusing known: [FileItem] = []) throws -> [FileItem] {
        let shared = Set(known.map(ObjectIdentifier.init))
        let byFolder = Dictionary(grouping: known) { key($0.url.deletingLastPathComponent()) }
        let remembered = Memory.load()
        var result: [FileItem] = []
        for (trash, base) in roots() {
            let items: [FileItem]
            do {
                items = try FileItem.load(directory: trash, showHidden: showHidden, reusing: byFolder[key(trash)] ?? [])
            } catch {
                if trash == home { throw error }
                continue // Papierkorb eines Laufwerks nicht lesbar: die anderen trotzdem zeigen
            }
            let origins = DSStore(contentsOf: trash.appendingPathComponent(".DS_Store"))?.origins ?? [:]
            result += items.map { item in
                let origin = remembered[key(item.url)].flatMap { $0.matches(item.url) ? URL(fileURLWithPath: $0.origin) : nil }
                    ?? origins[item.name].map { base.appendingPathComponent($0.folder).appendingPathComponent($0.name) }
                if item.origin == origin { return item }
                // Schon angezeigte Einträge nicht im Hintergrund ändern, sondern ersetzen.
                let fresh = shared.contains(ObjectIdentifier(item)) ? FileItem(url: item.url) : item
                fresh.origin = origin
                return fresh
            }
        }
        return result
    }

    /// Alles, was beim Leeren verschwindet (auch Ausgeblendetes).
    static func everything() throws -> [URL] {
        var result: [URL] = []
        for (trash, _) in roots() {
            do {
                result += try FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
            } catch {
                if trash == home { throw error }
            }
        }
        return result
    }

    // MARK: Ursprünglicher Ort

    /// macOS hält den Ort nur fest, wenn der Finder löscht. Was FinderX löscht, merkt es sich deshalb selbst.
    static func remember(_ moves: [FileUndo.Move]) {
        let new = moves.filter { contains($0.to) && !contains($0.from) }
        guard !new.isEmpty else { return }
        var entries = Memory.load().filter { path, _ in
            var st = stat()
            return lstat(path, &st) == 0 || errno != ENOENT // Verschwundenes vergessen
        }
        for m in new {
            guard let id = Memory.inode(m.to) else { continue }
            entries[key(m.to)] = Memory(origin: m.from.path, inode: id)
        }
        Memory.save(entries)
    }

    private struct Memory: Codable {
        let origin: String
        /// Unterscheidet eine spätere Datei gleichen Namens von der gemerkten.
        let inode: UInt64

        func matches(_ url: URL) -> Bool { Self.inode(url) == inode }

        static func inode(_ url: URL) -> UInt64? {
            var st = stat()
            return lstat(url.path, &st) == 0 ? UInt64(st.st_ino) : nil
        }

        static func load() -> [String: Memory] {
            Preferences.defaults.data(forKey: "trashOrigins")
                .flatMap { try? JSONDecoder().decode([String: Memory].self, from: $0) } ?? [:]
        }

        static func save(_ entries: [String: Memory]) {
            Preferences.defaults.set(try? JSONEncoder().encode(entries), forKey: "trashOrigins")
        }
    }

    // MARK: Zugriff

    /// Den Papierkorb gibt macOS nur mit Festplattenvollzugriff frei, ohne selbst danach zu fragen.
    static let accessTitle = "Für den Papierkorb braucht FinderX Festplattenvollzugriff."
    static let accessText = """
        macOS gibt den Papierkorb nur Apps mit dieser Erlaubnis frei. In den Systemeinstellungen FinderX einschalten \
        und die App danach neu starten.
        """

    static func explainAccess() {
        let alert = NSAlert()
        alert.messageText = accessTitle
        alert.informativeText = accessText
        alert.addButton(withTitle: "Systemeinstellungen öffnen")
        alert.addButton(withTitle: "Im Finder öffnen")
        alert.addButton(withTitle: "Abbrechen")
        switch alert.runModal() {
        case .alertFirstButtonReturn: Privacy.openSystemSettings()
        case .alertSecondButtonReturn: openInFinder()
        default: break
        }
    }

    static func openInFinder() {
        NSWorkspace.shared.open([home], withApplicationAt: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    static func isAccessError(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoPermissionError
    }
}
