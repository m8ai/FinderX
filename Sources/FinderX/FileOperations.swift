import AppKit

/// Callback für copyfile(): meldet kopierte Bytes, prüft auf Abbruch und merkt sich jeden Fehler.
/// Fehler dürfen nie still übergangen werden, sonst löscht "Verschieben" Originale ohne vollständige Kopie.
private let copyCallback: copyfile_callback_t = { what, stage, state, src, dst, ctx in
    let code = errno
    guard let ctx else { return COPYFILE_CONTINUE }
    let job = Unmanaged<CopyJob>.fromOpaque(ctx).takeUnretainedValue()
    if job.progress.isCancelled { return COPYFILE_QUIT }
    if what == COPYFILE_COPY_DATA {
        if stage == COPYFILE_PROGRESS {
            var copied: off_t = 0
            copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
            job.progress.setCurrent(bytes: Int64(copied))
        } else if stage == COPYFILE_ERR {
            job.record(src, dst, code)
            return COPYFILE_QUIT // beendet nur diese Datei; danach folgt COPYFILE_RECURSE_ERROR
        }
    } else if what == COPYFILE_RECURSE_ERROR || (what == COPYFILE_RECURSE_FILE && stage == COPYFILE_ERR) {
        job.record(src, dst, code)
        return job.mayContinue ? COPYFILE_SKIP : COPYFILE_QUIT
    } else if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH, let src {
        var st = stat()
        if lstat(src, &st) == 0 { job.progress.addDone(bytes: Int64(st.st_size)) }
    }
    return COPYFILE_CONTINUE
}

/// Zustand eines copyfile()-Aufrufs. Wird nur auf dem Arbeits-Thread benutzt.
private final class CopyJob {
    struct Failure { let source: String; let destination: String?; let code: Int32 }
    let progress: JobProgress
    /// Beim Kopieren einzelne unlesbare Dateien auslassen (und melden); beim Verschieben nie.
    let skipsUnreadable: Bool
    private(set) var failures: [Failure] = []

    init(progress: JobProgress, skipsUnreadable: Bool) {
        self.progress = progress
        self.skipsUnreadable = skipsUnreadable
    }

    func record(_ src: UnsafePointer<CChar>?, _ dst: UnsafePointer<CChar>?, _ code: Int32) {
        let path = src.map { String(cString: $0) } ?? ""
        guard !failures.contains(where: { $0.source == path }) else { return }
        failures.append(Failure(source: path, destination: dst.map { String(cString: $0) }, code: code))
    }

    /// Nur Probleme mit einzelnen Quelldateien sind überspringbar, nicht z. B. ein volles Ziel.
    var mayContinue: Bool {
        skipsUnreadable && failures.allSatisfy { [EACCES, EPERM, ENOTSUP, ENOENT].contains($0.code) }
    }
}

/// Dateioperationen: Kopieren, Verschieben, Löschen, Umbenennen, Neu anlegen, ZIP.
/// Längere Vorgänge laufen im Hintergrund mit Fortschrittsfenster; fast alles ist rückgängig machbar.
enum FileOps {
    private static let fm = FileManager.default
    private static let queue = DispatchQueue(label: "finderx.fileops", qos: .userInitiated)

    enum Conflict { case replace, skip, keepBoth }

    // Austauschbar, damit die Tests ohne Dialoge und ohne den echten Papierkorb laufen.
    /// Fragt, was mit dem neuen Element (1.) geschehen soll, wenn es am Ziel schon eines (2.) gibt.
    static var resolveConflict: (URL, URL) -> (Conflict, Bool) = { ConflictView.ask(new: $0, existing: $1) }
    /// Rückfrage vor endgültigem Löschen: Titel, Erklärung, Beschriftung des Knopfs.
    static var confirmDeletion: (String, String, String) -> Bool = askDeletion
    static var reportError: (String) -> Void = presentError
    /// Legt ein Element in den Papierkorb und liefert seinen neuen Ort.
    static var moveToTrash: (URL) throws -> URL? = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    private struct Step {
        let source: URL
        let destination: URL
        let replace: Bool
    }

    private struct Failed: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    // MARK: Pfade

    /// Gibt es an diesem Ort etwas? (Anders als fileExists auch bei Symlinks ins Leere.)
    static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    /// Echter Ort eines Ordners: Symlinks aufgelöst, Groß-/Kleinschreibung wie auf der Platte.
    private static func realPath(ofFolder url: URL) -> String {
        let r = url.resolvingSymlinksInPath()
        return (try? r.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? r.path
    }

    /// Echter Ort eines Elements; das Element selbst wird nicht verfolgt, falls es ein Symlink ist.
    private static func realPath(of url: URL) -> String {
        let parent = realPath(ofFolder: url.deletingLastPathComponent())
        return (parent == "/" ? "" : parent) + "/" + url.lastPathComponent
    }

    private static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder == "/" ? "/" : folder + "/")
    }

    /// Ordner (keine Pakete) haben keine Dateiendung: "Projekt v1.2" bleibt ganz.
    private static func isPlainFolder(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return v?.isDirectory == true && v?.isPackage != true
    }

    // MARK: Namen

    /// Liefert einen freien Namen im Ordner: "Name", "Name (2)", "Name (3)" …
    /// Mit `suffix` z. B. "Name - Kopie", "Name - Kopie (2)".
    /// `taken` enthält Namen (klein geschrieben), die in diesem Vorgang schon vergeben sind.
    static func availableURL(in dir: URL, base: String, ext: String, suffix: String = "", taken: Set<String> = []) -> URL {
        func make(_ n: Int) -> URL {
            var name = base + suffix
            if n > 1 { name += " (\(n))" }
            if !ext.isEmpty { name += "." + ext }
            return dir.appendingPathComponent(name)
        }
        var n = 1
        var candidate = make(n)
        while exists(candidate) || taken.contains(candidate.lastPathComponent.lowercased()) {
            n += 1
            candidate = make(n)
        }
        return candidate
    }

    /// Freier Name für eine Kopie von `source` in `dir`.
    static func availableURL(in dir: URL, for source: URL, suffix: String = "", taken: Set<String> = []) -> URL {
        let name = source.lastPathComponent
        let ext = isPlainFolder(source) ? "" : source.pathExtension
        let base = ext.isEmpty ? name : source.deletingPathExtension().lastPathComponent
        return availableURL(in: dir, base: base, ext: ext, suffix: suffix, taken: taken)
    }

    /// Verschieben/Umbenennen, auch wenn sich nur die Groß-/Kleinschreibung ändert.
    static func move(_ src: URL, to dst: URL) throws {
        if src.path != dst.path, src.path.lowercased() == dst.path.lowercased() {
            let tmp = src.deletingLastPathComponent().appendingPathComponent(".finderx-\(UUID().uuidString)")
            try fm.moveItem(at: src, to: tmp)
            do {
                try fm.moveItem(at: tmp, to: dst)
            } catch {
                try? fm.moveItem(at: tmp, to: src) // nicht unter dem Hilfsnamen liegen lassen
                throw error
            }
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
        guard !Trash.isRoot(target), !Trash.contains(target) else { completion([]); return } // dafür gibt es `trash`
        let targetPath = realPath(ofFolder: target)
        var steps: [Step] = []
        var applyToAll: Conflict?
        var taken: Set<String> = []

        for src in sources.map(\.standardizedFileURL) {
            let srcPath = realPath(of: src)
            let sameFolder = realPath(ofFolder: src.deletingLastPathComponent()) == targetPath
            if isInside(targetPath, srcPath) {
                showError("„\(src.lastPathComponent)“ kann nicht in sich selbst kopiert oder verschoben werden.", window: window)
                continue
            }
            if move && sameFolder { continue } // Verschieben in denselben Ordner: nichts zu tun

            var dst = target.appendingPathComponent(src.lastPathComponent)
            var replace = false
            if sameFolder {
                dst = availableURL(in: target, for: src, suffix: " - Kopie", taken: taken)
            } else if taken.contains(dst.lastPathComponent.lowercased()) {
                // Zwei gleichnamige Quellen (z. B. aus Suchergebnissen): beide behalten.
                dst = availableURL(in: target, for: src, taken: taken)
            } else if exists(dst) {
                let choice: Conflict
                if let all = applyToAll {
                    choice = all
                } else {
                    let (c, forAll) = resolveConflict(src, dst)
                    choice = c
                    if forAll { applyToAll = c }
                }
                switch choice {
                case .skip: continue
                case .replace:
                    if isInside(srcPath, realPath(of: dst)) {
                        showError("„\(src.lastPathComponent)“ kann den Ordner nicht ersetzen, in dem es selbst liegt.", window: window)
                        continue
                    }
                    replace = true
                case .keepBoth: dst = availableURL(in: target, for: src, taken: taken)
                }
            }
            taken.insert(dst.lastPathComponent.lowercased())
            steps.append(Step(source: src, destination: dst, replace: replace))
        }
        guard !steps.isEmpty else { completion([]); return }

        let progress = JobProgress()
        let verb = move ? "verschoben" : "kopiert"
        let title = "\(Format.elements(steps.count)) \(steps.count == 1 ? "wird" : "werden") nach „\(Format.displayName(target))“ \(verb)"
        let panel = ProgressPanel(title: title, progress: progress, parent: window)
        panel.start()

        queue.async {
            // Gesamtgröße ermitteln (für Prozent und Restzeit). Verschieben auf demselben
            // Laufwerk ist nur ein Umbenennen und braucht das nicht.
            progress.beginItem("Größe wird ermittelt …")
            let renames = steps.map { move && DropHelper.sameVolume($0.source, target) }
            var total: Int64 = 0
            for (s, isRename) in zip(steps, renames) where !isRename && !progress.isCancelled {
                total += size(of: s.source, progress: progress)
            }
            progress.setTotals(bytes: total, items: steps.count)

            var errors: [String] = []
            var done: [URL] = []
            var moves: [FileUndo.Move] = []     // alles in der Reihenfolge, in der es passiert ist
            var replaced: [FileUndo.Move] = []  // ersetzte Elemente, jetzt im Papierkorb
            for (step, isRename) in zip(steps, renames) {
                if progress.isCancelled { break }
                let name = step.source.lastPathComponent
                progress.beginItem(name)
                var trashed: FileUndo.Move?
                do {
                    if step.replace, let t = try moveToTrash(step.destination) {
                        trashed = FileUndo.Move(from: step.destination, to: t)
                    }
                    if exists(step.destination) { throw CocoaError(.fileWriteFileExists) }
                    if isRename {
                        try fm.moveItem(at: step.source, to: step.destination)
                    } else {
                        let skipped = try copy(step.source, to: step.destination, progress: progress, skipsUnreadable: !move)
                        errors += skipped.map { "Nicht kopiert: \($0)" }
                        if move {
                            // Erst löschen, wenn die Kopie vollständig ist.
                            do { try fm.removeItem(at: step.source) } catch {
                                errors.append("„\(name)“ wurde kopiert, aber das Original ließ sich nicht ganz löschen: \(error.localizedDescription)")
                            }
                        }
                    }
                    if let trashed { moves.append(trashed); replaced.append(trashed) }
                    moves.append(FileUndo.Move(from: step.source, to: step.destination))
                    done.append(step.destination)
                } catch {
                    if !progress.isCancelled { errors.append("\(name): \(error.localizedDescription)") }
                    // Ersetzen fehlgeschlagen oder abgebrochen: das alte Element zurückholen.
                    if let trashed {
                        do { try Self.move(trashed.to, to: trashed.from) } catch {
                            errors.append("Das ersetzte Element „\(trashed.from.lastPathComponent)“ liegt noch im Papierkorb: \(error.localizedDescription)")
                        }
                    }
                }
                progress.finishItem()
            }
            DispatchQueue.main.async {
                panel.finish()
                defer { panel.done() }
                if !errors.isEmpty { showError(summary(errors), window: window) }
                if move {
                    FileUndo.registerMoves(moves, name: "Verschieben")
                } else {
                    FileUndo.registerCreated(done, replaced: replaced, name: "Kopieren")
                }
                completion(done)
            }
        }
    }

    /// Lange Fehlerlisten kürzen, damit der Dialog auf den Bildschirm passt.
    private static func summary(_ errors: [String]) -> String {
        let shown = errors.prefix(10).joined(separator: "\n")
        return errors.count > 10 ? shown + "\n… und \(errors.count - 10) weitere" : shown
    }

    /// Kopiert mit copyfile() (APFS-Klone, Fortschritt, Abbruch) an einen freien Ort.
    /// Bei Abbruch oder Fehler wird das halbe Ziel entfernt. Liefert die ausgelassenen Dateien
    /// (nur mit `skipsUnreadable`), jeweils mit Grund.
    private static func copy(_ src: URL, to dst: URL, progress: JobProgress, skipsUnreadable: Bool) throws -> [String] {
        // Wichtig: Alles, was hier bei einem Fehler gelöscht wird, haben wir selbst angelegt.
        guard !exists(dst) else { throw CocoaError(.fileWriteFileExists) }
        let job = CopyJob(progress: progress, skipsUnreadable: skipsUnreadable)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyCallback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(job).toOpaque())
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_NOFOLLOW)
        let (result, code) = withExtendedLifetime(job) { () -> (Int32, Int32) in
            let r = copyfile(src.path, dst.path, state, flags)
            return (r, errno)
        }
        if progress.isCancelled && result != 0 {
            try? fm.removeItem(at: dst)
            throw CocoaError(.userCancelled)
        }
        // Ist das Element selbst betroffen (nicht nur eine Datei darin), ist nichts angekommen.
        let failedItself = job.failures.contains { $0.source == src.path }
        if result != 0 || failedItself || !(job.failures.isEmpty || job.mayContinue) {
            try? fm.removeItem(at: dst)
            guard let f = job.failures.first else { throw Failed(reason(code)) }
            let file = URL(fileURLWithPath: f.source).lastPathComponent
            throw Failed(file == src.lastPathComponent ? reason(f.code) : "„\(file)“: \(reason(f.code))")
        }
        return job.failures.map { f in
            // Keine angefangenen Dateien liegen lassen.
            if let d = f.destination {
                var st = stat()
                if lstat(d, &st) == 0, st.st_mode & S_IFMT != S_IFDIR { unlink(d) }
            }
            return "\(f.source) (\(reason(f.code)))"
        }
    }

    private static func reason(_ code: Int32) -> String {
        switch code {
        case ENOSPC, EDQUOT: "Auf dem Ziellaufwerk ist nicht genug Platz."
        case EACCES, EPERM: "Zugriff verweigert."
        case EROFS: "Das Ziellaufwerk ist schreibgeschützt."
        case EFBIG: "Die Datei ist zu groß für das Ziellaufwerk."
        case ENOTSUP: "Diese Art von Datei lässt sich nicht kopieren."
        case 0: "Unbekannter Fehler."
        default: String(cString: strerror(code))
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
                do {
                    if let r = try moveToTrash(url) { moves.append(FileUndo.Move(from: url, to: r)) }
                } catch {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
                progress.finishItem()
            }
            DispatchQueue.main.async {
                panel.finish()
                defer { panel.done() }
                if !errors.isEmpty { showError(summary(errors), window: window) }
                FileUndo.registerMoves(moves, name: "Löschen")
                completion()
            }
        }
    }

    /// Endgültig löschen (Umschalt+Entf), mit Rückfrage. Nicht rückgängig machbar.
    static func deletePermanently(_ urls: [URL], window: NSWindow?, completion: @escaping () -> Void) {
        let title = urls.count == 1 ? "„\(urls[0].lastPathComponent)“ endgültig löschen?"
                                    : "\(urls.count) Elemente endgültig löschen?"
        let info = urls.allSatisfy(Trash.contains)
            ? "Das lässt sich nicht rückgängig machen."
            : "Die Elemente werden nicht in den Papierkorb gelegt und können nicht wiederhergestellt werden."
        guard confirmDeletion(title, info, "Endgültig löschen") else { return }
        remove(urls, window: window, completion: completion)
    }

    private static func askDeletion(title: String, info: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: "Abbrechen")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func remove(_ urls: [URL], window: NSWindow?, completion: @escaping () -> Void) {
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
                defer { panel.done() }
                if !errors.isEmpty { showError(summary(errors), window: window) }
                completion()
            }
        }
    }

    // MARK: Papierkorb

    /// Leert den Papierkorb (auch die der angeschlossenen Laufwerke), mit Rückfrage. Nicht rückgängig machbar.
    static func emptyTrash(window: NSWindow?, completion: @escaping () -> Void) {
        let urls: [URL]
        do { urls = try Trash.everything() } catch {
            if Trash.isAccessError(error) { Trash.explainAccess() } else { showError(error.localizedDescription, window: window) }
            return
        }
        let count = urls.filter { $0.lastPathComponent != ".DS_Store" }.count
        guard count > 0 else { NSSound.beep(); return }
        guard confirmDeletion("Papierkorb leeren?",
                              "\(Format.elements(count)) \(count == 1 ? "wird" : "werden") endgültig gelöscht. Das lässt sich nicht rückgängig machen.",
                              "Papierkorb leeren") else { return }
        remove(urls, window: window, completion: completion)
    }

    /// Legt Elemente aus dem Papierkorb an ihren ursprünglichen Ort zurück. Fehlende Ordner werden neu angelegt.
    static func restore(_ items: [(trashed: URL, origin: URL)], window: NSWindow?, completion: @escaping ([URL]) -> Void) {
        var steps: [Step] = []
        var applyToAll: Conflict?
        var taken: Set<String> = [] // vollständige Pfade, klein geschrieben
        for (src, origin) in items {
            var dst = origin.standardizedFileURL
            let dir = dst.deletingLastPathComponent()
            let takenHere = { Set(taken.filter { ($0 as NSString).deletingLastPathComponent == dir.path.lowercased() }
                                       .map { ($0 as NSString).lastPathComponent }) }
            var replace = false
            if taken.contains(dst.path.lowercased()) {
                dst = availableURL(in: dir, for: dst, taken: takenHere())
            } else if exists(dst) {
                let choice: Conflict
                if let all = applyToAll { choice = all } else {
                    let (c, forAll) = resolveConflict(src, dst)
                    choice = c
                    if forAll { applyToAll = c }
                }
                switch choice {
                case .skip: continue
                case .replace: replace = true
                case .keepBoth: dst = availableURL(in: dir, for: dst, taken: takenHere())
                }
            }
            taken.insert(dst.path.lowercased())
            steps.append(Step(source: src, destination: dst, replace: replace))
        }
        guard !steps.isEmpty else { completion([]); return }

        let progress = JobProgress()
        progress.setTotals(bytes: 0, items: steps.count)
        let panel = ProgressPanel(title: "\(Format.elements(steps.count)) \(steps.count == 1 ? "wird" : "werden") zurückgelegt",
                                  progress: progress, parent: window, showsBytes: false)
        panel.start()
        queue.async {
            var moves: [FileUndo.Move] = []
            var done: [URL] = []
            var errors: [String] = []
            for step in steps {
                if progress.isCancelled { break }
                progress.beginItem(step.destination.lastPathComponent)
                var replaced: FileUndo.Move?
                do {
                    try fm.createDirectory(at: step.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if step.replace, let t = try moveToTrash(step.destination) {
                        replaced = FileUndo.Move(from: step.destination, to: t)
                    }
                    if exists(step.destination) { throw CocoaError(.fileWriteFileExists) }
                    try fm.moveItem(at: step.source, to: step.destination)
                    if let replaced { moves.append(replaced) }
                    moves.append(FileUndo.Move(from: step.source, to: step.destination))
                    done.append(step.destination)
                } catch {
                    errors.append("\(step.destination.lastPathComponent): \(error.localizedDescription)")
                    if let replaced {
                        do { try Self.move(replaced.to, to: replaced.from) } catch {
                            errors.append("Das ersetzte Element „\(replaced.from.lastPathComponent)“ liegt noch im Papierkorb: \(error.localizedDescription)")
                        }
                    }
                }
                progress.finishItem()
            }
            DispatchQueue.main.async {
                panel.finish()
                defer { panel.done() }
                if !errors.isEmpty { showError(summary(errors), window: window) }
                FileUndo.registerMoves(moves, name: "Zurücklegen")
                completion(done)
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
        let base = urls.count > 1 ? "Archiv"
            : isPlainFolder(first) ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
        let zip = availableURL(in: dir, base: base, ext: "zip")
        let args: [String]
        let tool: String
        if urls.count == 1 {
            tool = "/usr/bin/ditto"
            args = ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, zip.path]
        } else {
            tool = "/usr/bin/zip"
            // "./" davor: Sonst gilt eine Datei namens "-m" als Option (und zip löscht die Originale).
            args = ["-r", "-y", "-q", zip.path] + urls.map { "./" + $0.lastPathComponent }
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
                // Fehlerausgabe laufend lesen, sonst bleibt das Programm bei vollem Puffer hängen.
                var errData = Data()
                let reader = DispatchGroup()
                DispatchQueue.global().async(group: reader) {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                }
                while process.isRunning {
                    if progress.isCancelled { process.terminate() }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                reader.wait()
                if process.terminationStatus != 0 && !progress.isCancelled {
                    message = String(data: errData.prefix(2000), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if message?.isEmpty ?? true { message = "Fehlercode \(process.terminationStatus)" }
                }
            } catch {
                message = error.localizedDescription
            }
            let ok = message == nil && !progress.isCancelled
            if !ok { try? fm.removeItem(at: output) }
            DispatchQueue.main.async {
                panel.finish()
                defer { panel.done() }
                if let message { showError(message, window: window) }
                if ok { FileUndo.registerCreated([output], name: undoName) }
                completion(ok ? output : nil)
            }
        }
    }

    // MARK: Hilfen

    static func showError(_ message: String, window: NSWindow?) {
        reportError(message)
    }

    private static func presentError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Der Vorgang konnte nicht abgeschlossen werden."
        alert.informativeText = message
        alert.runModal()
    }
}
