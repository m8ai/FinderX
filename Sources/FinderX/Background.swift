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
            self?.pending?.cancel()
            let work = DispatchWorkItem(block: onChange)
            self?.pending = work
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
    private var token = CancelToken()

    func cachedSize(_ url: URL) -> Int64? {
        guard let entry = cache[url], Date().timeIntervalSince(entry.date) < 120 else { return nil }
        return entry.size
    }

    /// Bricht alle laufenden Berechnungen ab (z. B. beim Ordnerwechsel).
    func cancelAll() {
        token.cancel()
        token = CancelToken()
        queue.cancelAllOperations()
    }

    func calculate(_ url: URL, completion: @escaping (Int64) -> Void) {
        let token = self.token
        queue.addOperation {
            guard let result = Self.measure(url, token: token) else { return }
            DispatchQueue.main.async {
                self.cache[url] = (result.size, result.files, result.folders, Date())
                if !token.isCancelled { completion(result.size) }
            }
        }
    }

    /// Größe, Anzahl Dateien und Ordner (synchron, für Hintergrund-Threads).
    static func measure(_ url: URL, token: CancelToken?) -> (size: Int64, files: Int, folders: Int)? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                     options: [], errorHandler: { _, _ in true }) else { return nil }
        var size: Int64 = 0, files = 0, folders = 0, n = 0
        for case let child as URL in e {
            n += 1
            if n % 500 == 0, token?.isCancelled == true { return nil }
            guard let v = try? child.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isRegularFile == true {
                files += 1
                size += Int64(v.fileSize ?? 0)
            } else if v.isDirectory == true {
                folders += 1
            }
        }
        return (size, files, folders)
    }
}
