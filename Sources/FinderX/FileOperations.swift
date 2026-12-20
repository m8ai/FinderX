import AppKit

/// Callback für copyfile(): meldet kopierte Bytes und prüft auf Abbruch.
private let copyCallback: copyfile_callback_t = { what, stage, state, src, _, ctx in
    guard let ctx else { return COPYFILE_CONTINUE }
    let progress = Unmanaged<JobProgress>.fromOpaque(ctx).takeUnretainedValue()
    if progress.isCancelled { return COPYFILE_QUIT }
    if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
        var copied: off_t = 0
        copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
        progress.setCurrent(bytes: Int64(copied))
    } else if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH, let src {
        var st = stat()
        if lstat(src, &st) == 0 { progress.addDone(bytes: Int64(st.st_size)) }
    } else if what == COPYFILE_RECURSE_ERROR || what == COPYFILE_COPY_DATA && stage == COPYFILE_ERR {
        return COPYFILE_SKIP
    }
    return COPYFILE_CONTINUE
}

/// Dateioperationen: Kopieren, Verschieben, Löschen, Umbenennen, Neu anlegen, ZIP.
/// Längere Vorgänge laufen im Hintergrund mit Fortschrittsfenster; fast alles ist rückgängig machbar.
enum FileOps {
    private static let fm = FileManager.default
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
        while fm.fileExists(atPath: candidate.path) || (try? fm.destinationOfSymbolicLink(atPath: candidate.path)) != nil {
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

    /// Verschieben/Umbenennen, auch wenn sich nur die Groß-/Kleinschreibung ändert.
    static func move(_ src: URL, to dst: URL) throws {
        if src.path != dst.path, src.path.lowercased() == dst.path.lowercased() {
            let tmp = src.deletingLastPathComponent().appendingPathComponent(".finderx-\(UUID().uuidString)")
            try fm.moveItem(at: src, to: tmp)
            try fm.moveItem(at: tmp, to: dst)
        } else {
            try fm.moveItem(at: src, to: dst)
        }
    }

    // MARK: Kopieren / Verschieben

    /// Kopiert oder verschiebt `sources` nach `dir`. Konflikte werden per Dialog abgefragt.
    /// `completion` läuft auf dem Main-Thread mit den Ziel-URLs.
    static func transfer(_ sources: [URL], into dir: URL, move: Bool, window: NSWindow?,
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
            if move && parent.pathKey == target.pathKey { continue } // Verschieben in denselben Ordner: nichts zu tun

            var dst = target.appendingPathComponent(src.lastPathComponent)
            var replace = false
            if !move && parent.pathKey == target.pathKey {
                dst = availableURL(in: target, for: src.lastPathComponent, suffix: " - Kopie")
            } else if fm.fileExists(atPath: dst.path) {
                let choice: Conflict
                if let all = applyToAll {
                    choice = all
                } else {
                    let (c, forAll) = askConflict(name: src.lastPathComponent)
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

        let progress = JobProgress()
        let verb = move ? "verschoben" : "kopiert"
        let title = "\(Format.elements(steps.count)) \(steps.count == 1 ? "wird" : "werden") nach „\(Format.displayName(target))“ \(verb)"
        let panel = ProgressPanel(title: title, progress: progress, parent: window)
        panel.start()

        queue.async {
            // Gesamtgröße ermitteln (für Prozent und Restzeit)
            progress.beginItem("Größe wird ermittelt …")
            var total: Int64 = 0
            for s in steps where !progress.isCancelled {
                total += size(of: s.source, progress: progress)
            }
            progress.setTotals(bytes: total, items: steps.count)

            var errors: [String] = []
            var done: [FileUndo.Move] = []
            for step in steps {
                if progress.isCancelled { break }
                progress.beginItem(step.source.lastPathComponent)
                do {
                    if step.replace {
                        try fm.trashItem(at: step.destination, resultingItemURL: nil)
                    }
                    if move && DropHelper.sameVolume(step.source, step.destination.deletingLastPathComponent()) {
                        try fm.moveItem(at: step.source, to: step.destination)
                        progress.addDone(bytes: size(of: step.destination, progress: nil))
                    } else {
                        try copy(step.source, to: step.destination, progress: progress)
                        if move { try fm.removeItem(at: step.source) }
                    }
                    done.append(FileUndo.Move(from: step.source, to: step.destination))
                } catch {
                    if !progress.isCancelled {
                        errors.append("\(step.source.lastPathComponent): \(error.localizedDescription)")
                    }
                }
                progress.finishItem()
            }
            DispatchQueue.main.async {
                panel.finish()
                if !errors.isEmpty { showError(errors.joined(separator: "\n"), window: window) }
                if move {
                    FileUndo.registerMoves(done, name: "Verschieben")
                } else {
                    FileUndo.registerCreated(done.map(\.to), name: "Kopieren")
                }
                completion(done.map(\.to))
            }
        }
    }

    /// Kopiert mit copyfile() (APFS-Klone, Fortschritt, Abbruch). Bei Abbruch wird das halbe Ziel entfernt.
    private static func copy(_ src: URL, to dst: URL, progress: JobProgress) throws {
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let ctx = Unmanaged.passUnretained(progress).toOpaque()
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyCallback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), ctx)
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_NOFOLLOW)
        let result = withExtendedLifetime(progress) { copyfile(src.path, dst.path, state, flags) }
        if result != 0 {
            let code = errno
            try? fm.removeItem(at: dst)
            if progress.isCancelled { throw CocoaError(.userCancelled) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    private static func size(of url: URL, progress: JobProgress?) -> Int64 {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if isDir.boolValue {
            let token = CancelToken()
            if progress?.isCancelled == true { token.cancel() }
            return FolderSizeCalculator.measure(url, token: token)?.size ?? 0
        }
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private static func askConflict(name: String) -> (Conflict, Bool) {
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

    // MARK: Löschen (im Hintergrund)

    static func trash(_ urls: [URL], window: NSWindow?, completion: @escaping () -> Void) {
        let progress = JobProgress()
        progress.setTotals(bytes: 0, items: urls.count)
        let panel = ProgressPanel(title: "\(Format.elements(urls.count)) \(urls.count == 1 ? "wird" : "werden") in den Papierkorb gelegt",
                                  progress: progress, parent: window, showsBytes: false)
        panel.start()
        queue.async {
            var moves: [FileUndo.Move] = []
            var errors: [String] = []
            for url in urls {
                if progress.isCancelled { break }
                progress.beginItem(url.lastPathComponent)
                var result: NSURL?
                do {
                    try fm.trashItem(at: url, resultingItemURL: &result)
                    if let r = result as URL? { moves.append(FileUndo.Move(from: url, to: r)) }
                } catch {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
                progress.finishItem()
            }
            DispatchQueue.main.async {
                panel.finish()
                if !errors.isEmpty { showError(errors.joined(separator: "\n"), window: window) }
                FileUndo.registerMoves(moves, name: "Löschen")
                completion()
            }
        }
    }

    /// Endgültig löschen (Umschalt+Entf), mit Rückfrage. Nicht rückgängig machbar.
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

        let progress = JobProgress()
        progress.setTotals(bytes: 0, items: urls.count)
        let panel = ProgressPanel(title: "\(Format.elements(urls.count)) \(urls.count == 1 ? "wird" : "werden") gelöscht",
                                  progress: progress, parent: window, showsBytes: false)
        panel.start()
        queue.async {
            var errors: [String] = []
            for url in urls {
                if progress.isCancelled { break }
                progress.beginItem(url.lastPathComponent)
                do { try fm.removeItem(at: url) }
                catch { errors.append("\(url.lastPathComponent): \(error.localizedDescription)") }
                progress.finishItem()
            }
            DispatchQueue.main.async {
                panel.finish()
                if !errors.isEmpty { showError(errors.joined(separator: "\n"), window: window) }
                completion()
            }
        }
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
            try move(url, to: dst)
            FileUndo.registerMoves([FileUndo.Move(from: url, to: dst)], name: "Umbenennen")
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
            FileUndo.registerCreated([url], name: "Neuer Ordner")
            return url
        } catch {
            showError(error.localizedDescription, window: window)
            return nil
        }
    }

    static func newTextFile(in dir: URL, window: NSWindow?) -> URL? {
        let url = availableURL(in: dir, base: "Neues Textdokument", ext: "txt")
        if fm.createFile(atPath: url.path, contents: Data()) {
            FileUndo.registerCreated([url], name: "Neues Textdokument")
            return url
        }
        showError("Die Datei konnte nicht erstellt werden.", window: window)
        return nil
    }

    // MARK: ZIP

    /// Erstellt ein ZIP-Archiv ("Senden an › ZIP-komprimierter Ordner").
    static func compress(_ urls: [URL], window: NSWindow?, completion: @escaping (URL?) -> Void) {
        guard let first = urls.first else { return }
        let dir = first.deletingLastPathComponent()
        guard urls.allSatisfy({ $0.deletingLastPathComponent().pathKey == dir.pathKey }) else {
            showError("Zum Komprimieren müssen alle Elemente im selben Ordner liegen.", window: window)
            return
        }
        let base = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archiv"
        let zip = availableURL(in: dir, base: base, ext: "zip")
        let args: [String]
        let tool: String
        if urls.count == 1 {
            tool = "/usr/bin/ditto"
            args = ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, zip.path]
        } else {
            tool = "/usr/bin/zip"
            args = ["-r", "-y", "-q", zip.path] + urls.map(\.lastPathComponent)
        }
        runTool(tool, args, cwd: dir, title: "„\(zip.lastPathComponent)“ wird erstellt", output: zip,
                undoName: "Komprimieren", window: window, completion: completion)
    }

    /// Entpackt ein ZIP in einen gleichnamigen Ordner ("Alle extrahieren").
    static func extract(_ zip: URL, window: NSWindow?, completion: @escaping (URL?) -> Void) {
        let dest = availableURL(in: zip.deletingLastPathComponent(), base: zip.deletingPathExtension().lastPathComponent, ext: "")
        runTool("/usr/bin/ditto", ["-x", "-k", zip.path, dest.path], cwd: zip.deletingLastPathComponent(),
                title: "„\(zip.lastPathComponent)“ wird extrahiert", output: dest,
                undoName: "Extrahieren", window: window, completion: completion)
    }

    private static func runTool(_ tool: String, _ args: [String], cwd: URL, title: String, output: URL,
                                undoName: String, window: NSWindow?, completion: @escaping (URL?) -> Void) {
        let progress = JobProgress()
        progress.beginItem(output.lastPathComponent)
        let panel = ProgressPanel(title: title, progress: progress, parent: window, showsBytes: false)
        panel.start()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.currentDirectoryURL = cwd
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice
        queue.async {
            var message: String?
            do {
                try process.run()
                while process.isRunning {
                    if progress.isCancelled { process.terminate() }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                if process.terminationStatus != 0 && !progress.isCancelled {
                    let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if message?.isEmpty ?? true { message = "Fehlercode \(process.terminationStatus)" }
                }
            } catch {
                message = error.localizedDescription
            }
            let ok = message == nil && !progress.isCancelled
            if !ok { try? fm.removeItem(at: output) }
            DispatchQueue.main.async {
                panel.finish()
                if let message { showError(message, window: window) }
                if ok { FileUndo.registerCreated([output], name: undoName) }
                completion(ok ? output : nil)
            }
        }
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
