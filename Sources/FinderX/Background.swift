import Foundation

/// Beobachtet einen Ordner und meldet Änderungen (gebündelt), damit die Liste sich selbst aktualisiert.
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    func watch(_ url: URL, onChange: @escaping () -> Void) {
        stop()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend, .attrib, .link], queue: .main)
        src.setEventHandler { [weak self] in
            // Nicht bei jedem Ereignis neu warten: Sonst käme während langer Schreibvorgänge nie eine Meldung.
            guard let self, self.pending == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                self?.pending = nil
                onChange()
            }
            self.pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    func stop() {
        pending?.cancel()
        pending = nil
        source?.cancel()
        source = nil
    }

    deinit { stop() }
}

/// Abbruch-Merker, der von Hintergrund-Threads gelesen werden darf.
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

/// Berechnet Ordnergrößen im Hintergrund.
final class FolderSizeCalculator {
    static let shared = FolderSizeCalculator()

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()
    private var cache: [URL: (size: Int64, files: Int, folders: Int, date: Date)] = [:]

    /// Eine laufende Berechnung und alle Listen (Tabs), die auf das Ergebnis warten.
    private final class Job {
        let token = CancelToken()
        var waiting: [ObjectIdentifier: (Int64) -> Void] = [:]
    }
    private var jobs: [URL: Job] = [:]

    func cachedSize(_ url: URL) -> Int64? {
        guard let entry = cache[url], Date().timeIntervalSince(entry.date) < 120 else { return nil }
        return entry.size
    }

    /// `owner` (ein Tab) will keine Ergebnisse mehr. Andere Tabs bleiben unberührt;
    /// Berechnungen, auf die niemand mehr wartet, werden abgebrochen.
    func cancel(owner: AnyObject) {
        for (url, job) in jobs {
            guard job.waiting.removeValue(forKey: ObjectIdentifier(owner)) != nil, job.waiting.isEmpty else { continue }
            job.token.cancel()
            jobs[url] = nil
        }
    }

    /// Nur vom Main-Thread aufrufen. Läuft für den Ordner schon eine Berechnung, wird sie mitbenutzt.
    func calculate(_ url: URL, owner: AnyObject, completion: @escaping (Int64) -> Void) {
        if let job = jobs[url] {
            job.waiting[ObjectIdentifier(owner)] = completion
            return
        }
        let job = Job()
        job.waiting[ObjectIdentifier(owner)] = completion
        jobs[url] = job
        queue.addOperation {
            let result = job.token.isCancelled ? nil : Self.measure(url, token: job.token)
            DispatchQueue.main.async {
                if self.jobs[url] === job { self.jobs[url] = nil }
                guard let result else { return }
                if self.cache.count > 5000 {
                    let now = Date()
                    self.cache = self.cache.filter { now.timeIntervalSince($0.value.date) < 120 }
                }
                self.cache[url] = (result.size, result.files, result.folders, Date())
                job.waiting.values.forEach { $0(result.size) }
            }
        }
    }

    /// Größe, Anzahl Dateien und Ordner (synchron, für Hintergrund-Threads).
    /// Nutzt fts(3) direkt: liefert die stat-Daten ohne URL-Objekte und ist ein Vielfaches
    /// schneller als FileManager.enumerator mit resourceValues.
    static func measure(_ url: URL, token: CancelToken?) -> (size: Int64, files: Int, folders: Int)? {
        var size: Int64 = 0, files = 0, folders = 0, n = 0
        let ok: Bool = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            let dup = strdup(path)
            defer { free(dup) }
            var argv: [UnsafeMutablePointer<CChar>?] = [dup, nil]
            guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return false }
            defer { fts_close(fts) }
            while let ent = fts_read(fts) {
                n += 1
                if n % 1000 == 0, token?.isCancelled == true { return false }
                let level = ent.pointee.fts_level
                switch Int32(ent.pointee.fts_info) {
                case FTS_D:
                    if level > 0 { folders += 1 }
                case FTS_F:
                    files += 1
                    if let st = ent.pointee.fts_statp { size += Int64(st.pointee.st_size) }
                default:
                    break
                }
            }
            return true
        }
        return ok ? (size, files, folders) : nil
    }
}
