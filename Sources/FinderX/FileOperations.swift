import AppKit

/// Dateioperationen: Kopieren, Verschieben, Löschen, Umbenennen, Neu anlegen.
enum FileOps {
    private static let fm = FileManager.default
    /// Serielle Queue, damit große Kopiervorgänge die Oberfläche nicht blockieren.
    private static let queue = DispatchQueue(label: "finderx.fileops", qos: .userInitiated)

    enum Conflict { case replace, skip, keepBoth }

    private struct Step {
        let source: URL
        let destination: URL
        let replace: Bool
    }

    // MARK: Namen

    /// Liefert einen freien Namen im Ordner: "Name", "Name (2)", "Name (3)" …
    /// Mit `suffix` z. B. "Name - Kopie", "Name - Kopie (2)".
    static func availableURL(in dir: URL, base: String, ext: String, suffix: String = "") -> URL {
        func make(_ n: Int) -> URL {
            var name = base + suffix
            if n > 1 { name += " (\(n))" }
            if !ext.isEmpty { name += "." + ext }
            return dir.appendingPathComponent(name)
        }
        var n = 1
        var candidate = make(n)
        while fm.fileExists(atPath: candidate.path) || isBrokenSymlink(candidate) {
            n += 1
            candidate = make(n)
        }
        return candidate
    }

    static func availableURL(in dir: URL, for name: String, suffix: String = "") -> URL {
        let url = URL(fileURLWithPath: name)
        let ext = url.pathExtension
        let base = ext.isEmpty ? name : url.deletingPathExtension().lastPathComponent
        return availableURL(in: dir, base: base, ext: ext, suffix: suffix)
    }

    private static func isBrokenSymlink(_ url: URL) -> Bool {
        (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    // MARK: Kopieren / Verschieben

    /// Kopiert oder verschiebt `sources` nach `dir`. Konflikte werden per Dialog abgefragt.
    /// `completion` läuft auf dem Main-Thread mit den Ziel-URLs.
    static func transfer(_ sources: [URL], into dir: URL, move: Bool, window: NSWindow?,
                         progress: @escaping (String?) -> Void,
                         completion: @escaping ([URL]) -> Void) {
        let target = dir.standardizedFileURL
        var steps: [Step] = []
        var applyToAll: Conflict?

        for src in sources.map(\.standardizedFileURL) {
            let parent = src.deletingLastPathComponent().standardizedFileURL
            if target.path == src.path || target.path.hasPrefix(src.path + "/") {
                showError("„\(src.lastPathComponent)“ kann nicht in sich selbst kopiert oder verschoben werden.", window: window)
                continue
            }
            if move && parent == target { continue } // Verschieben in denselben Ordner: nichts zu tun

            var dst = target.appendingPathComponent(src.lastPathComponent)
            var replace = false
            if !move && parent == target {
                dst = availableURL(in: target, for: src.lastPathComponent, suffix: " - Kopie")
            } else if fm.fileExists(atPath: dst.path) {
                let choice: Conflict
                if let all = applyToAll {
                    choice = all
                } else {
                    let (c, forAll) = askConflict(name: src.lastPathComponent, window: window)
                    choice = c
                    if forAll { applyToAll = c }
                }
                switch choice {
                case .skip: continue
                case .replace: replace = true
                case .keepBoth: dst = availableURL(in: target, for: src.lastPathComponent)
                }
            }
            steps.append(Step(source: src, destination: dst, replace: replace))
        }

        guard !steps.isEmpty else { completion([]); return }
        progress((move ? "Verschiebe " : "Kopiere ") + Format.elements(steps.count) + " …")

        queue.async {
            var errors: [String] = []
            var done: [URL] = []
            for step in steps {
                do {
                    if step.replace {
                        try fm.trashItem(at: step.destination, resultingItemURL: nil)
                    }
                    if move {
                        try fm.moveItem(at: step.source, to: step.destination)
                    } else {
                        try fm.copyItem(at: step.source, to: step.destination)
                    }
                    done.append(step.destination)
                } catch {
                    errors.append("\(step.source.lastPathComponent): \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                progress(nil)
                if !errors.isEmpty { showError(errors.joined(separator: "\n"), window: window) }
                completion(done)
            }
        }
    }

    private static func askConflict(name: String, window: NSWindow?) -> (Conflict, Bool) {
        let alert = NSAlert()
        alert.messageText = "„\(name)“ ist im Zielordner bereits vorhanden."
        alert.informativeText = "Was möchtest du tun?"
        alert.addButton(withTitle: "Ersetzen")
        alert.addButton(withTitle: "Beide behalten")
        alert.addButton(withTitle: "Überspringen")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Für alle weiteren Konflikte übernehmen"
        let response = alert.runModal()
        let forAll = alert.suppressionButton?.state == .on
        switch response {
        case .alertFirstButtonReturn: return (.replace, forAll)
        case .alertSecondButtonReturn: return (.keepBoth, forAll)
        default: return (.skip, forAll)
        }
    }

    // MARK: Löschen

    static func trash(_ urls: [URL], window: NSWindow?) {
        var errors: [String] = []
        for url in urls {
            do { try fm.trashItem(at: url, resultingItemURL: nil) }
            catch { errors.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        if !errors.isEmpty { showError(errors.joined(separator: "\n"), window: window) }
    }

    /// Endgültig löschen (Umschalt+Entf), mit Rückfrage.
    static func deletePermanently(_ urls: [URL], window: NSWindow?, completion: @escaping () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = urls.count == 1
            ? "„\(urls[0].lastPathComponent)“ endgültig löschen?"
            : "\(urls.count) Elemente endgültig löschen?"
        alert.informativeText = "Die Elemente werden nicht in den Papierkorb gelegt und können nicht wiederhergestellt werden."
        alert.addButton(withTitle: "Endgültig löschen")
        alert.addButton(withTitle: "Abbrechen")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var errors: [String] = []
        for url in urls {
            do { try fm.removeItem(at: url) }
            catch { errors.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        if !errors.isEmpty { showError(errors.joined(separator: "\n"), window: window) }
        completion()
    }

    // MARK: Umbenennen / Neu

    /// Benennt um und gibt die neue URL zurück (oder nil bei Fehler/Abbruch).
    static func rename(_ url: URL, to newName: String, window: NSWindow?) -> URL? {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != url.lastPathComponent else { return nil }
        if name.contains("/") || name.contains(":") {
            showError("Ein Dateiname darf die Zeichen / und : nicht enthalten.", window: window)
            return nil
        }
        let dst = url.deletingLastPathComponent().appendingPathComponent(name)
        let caseOnly = name.lowercased() == url.lastPathComponent.lowercased()
        if !caseOnly && fm.fileExists(atPath: dst.path) {
            showError("In diesem Ordner gibt es bereits ein Element mit dem Namen „\(name)“.", window: window)
            return nil
        }
        do {
            if caseOnly {
                // Nur Groß-/Kleinschreibung geändert: über einen Zwischennamen umbenennen.
                let tmp = url.deletingLastPathComponent().appendingPathComponent(".finderx-rename-\(UUID().uuidString)")
                try fm.moveItem(at: url, to: tmp)
                try fm.moveItem(at: tmp, to: dst)
            } else {
                try fm.moveItem(at: url, to: dst)
            }
            return dst
        } catch {
            showError(error.localizedDescription, window: window)
            return nil
        }
    }

    static func newFolder(in dir: URL, window: NSWindow?) -> URL? {
        let url = availableURL(in: dir, base: "Neuer Ordner", ext: "")
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            return url
        } catch {
            showError(error.localizedDescription, window: window)
            return nil
        }
    }

    static func newTextFile(in dir: URL, window: NSWindow?) -> URL? {
        let url = availableURL(in: dir, base: "Neues Textdokument", ext: "txt")
        if fm.createFile(atPath: url.path, contents: Data()) { return url }
        showError("Die Datei konnte nicht erstellt werden.", window: window)
        return nil
    }

    // MARK: Hilfen

    static func showError(_ message: String, window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Der Vorgang konnte nicht abgeschlossen werden."
        alert.informativeText = message
        alert.runModal()
    }
}
