import CoreServices
import Foundation

/// Suche in einem Ordner samt Unterordnern. Zwei Quellen laufen gleichzeitig:
/// Spotlight liefert Treffer sofort und kennt auch Dateiinhalte; der Durchlauf über das Dateisystem
/// findet Namen auch dort, wo Spotlight nichts weiß (externe Laufwerke, Library, neue Dateien).
final class FolderSearch {
    struct Summary: Equatable {
        var count = 0
        /// Treffer, deren Name den Suchbegriff nicht enthält.
        var contentOnly = 0
        var limited = false
    }

    static let limit = 5000
    /// Spotlight-Abfrage: Ausdruck und Ordner hinein, Pfade heraus. In Tests ersetzt.
    static var spotlight: (_ expression: String, _ folder: String) -> [String] = FolderSearch.runSpotlight

    private let root: URL
    /// Pfadanfang der Treffer beider Quellen: Sie melden echte Pfade (/private/tmp statt /tmp).
    private let realRoot: String
    private let query: String
    private let showHidden: Bool
    private let contents: Bool
    private let onItems: ([FileItem]) -> Void
    private let onFinish: (Summary) -> Void
    private let token = CancelToken()

    // Von beiden Quellen benutzt, nur unter `lock`.
    private let lock = NSLock()
    private var seen: Set<String> = []
    private var summary = Summary()

    /// `onItems` und `onFinish` werden auf dem Main-Thread aufgerufen, nach `cancel()` nicht mehr.
    init(root: URL, query: String, showHidden: Bool, contents: Bool,
         onItems: @escaping ([FileItem]) -> Void, onFinish: @escaping (Summary) -> Void) {
        self.root = root
        realRoot = Self.realPath(root.path)
        self.query = query
        self.showHidden = showHidden
        self.contents = contents
        self.onItems = onItems
        self.onFinish = onFinish
    }

    func start() {
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        queue.async(group: group) { self.searchSpotlight() }
        queue.async(group: group) { self.walk() }
        group.notify(queue: .main) {
            if !self.token.isCancelled { self.onFinish(self.summary) }
        }
    }

    func cancel() { token.cancel() }

    // MARK: Quellen

    private func walk() {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !showHidden { options.insert(.skipsHiddenFiles) }
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [], options: options,
                                                     errorHandler: { _, _ in true }) else { return }
        var batch: [FileItem] = []
        var lastFlush = Date()
        for case let found as URL in e {
            if token.isCancelled { return }
            if nameMatches(found.lastPathComponent) {
                let url = relativePath(found.path).map { root.appendingPathComponent($0) } ?? found
                guard let isNew = claim(url, byName: true) else { break } // Obergrenze erreicht
                if isNew { batch.append(FileItem(url: url)) }
            }
            if !batch.isEmpty, Date().timeIntervalSince(lastFlush) > 0.3 {
                deliver(batch)
                batch = []
                lastFlush = Date()
            }
        }
        deliver(batch)
    }

    private func searchSpotlight() {
        var packages: [String: Bool] = [:]
        var batch: [FileItem] = []
        for path in Self.spotlight(Self.expression(query, contents: contents), realRoot) {
            if token.isCancelled { return }
            guard let relative = relativePath(path), isVisible(relative, packages: &packages) else { continue }
            let url = root.appendingPathComponent(relative)
            let item = FileItem(url: url)
            // Der Index kann veraltet sein; ausgeblendete Dateien gibt es auch ohne Punkt im Namen.
            guard item.exists, showHidden || !item.isHidden else { continue }
            guard let isNew = claim(url, byName: nameMatches(item.name)) else { break }
            if isNew { batch.append(item) }
            if batch.count >= 200 { deliver(batch); batch = [] }
        }
        deliver(batch)
    }

    // MARK: Treffer

    /// Pfad unterhalb des durchsuchten Ordners.
    private func relativePath(_ path: String) -> String? {
        let prefix = realRoot == "/" ? "/" : realRoot + "/"
        guard path.hasPrefix(prefix), path.count > prefix.count else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    private func nameMatches(_ name: String) -> Bool { name.localizedCaseInsensitiveContains(query) }

    /// Merkt einen Treffer vor. `false`, wenn die andere Quelle ihn schon hat, `nil` ab der Obergrenze.
    private func claim(_ url: URL, byName: Bool) -> Bool? {
        lock.lock(); defer { lock.unlock() }
        // Schreibweise von Umlauten vereinheitlichen, sonst erscheinen Treffer doppelt.
        let key = url.path.precomposedStringWithCanonicalMapping
        if seen.contains(key) { return false }
        guard summary.count < Self.limit else { summary.limited = true; return nil }
        seen.insert(key)
        summary.count += 1
        if !byName { summary.contentOnly += 1 }
        return true
    }

    private func deliver(_ items: [FileItem]) {
        guard !items.isEmpty else { return }
        DispatchQueue.main.async { if !self.token.isCancelled { self.onItems(items) } }
    }

    /// Dieselben Regeln wie beim Durchlauf: nichts aus Paketen, Ausgeblendetes nur auf Wunsch.
    private func isVisible(_ relative: String, packages: inout [String: Bool]) -> Bool {
        let parts = relative.split(separator: "/")
        if !showHidden, parts.contains(where: { $0.hasPrefix(".") }) { return false }
        var folder = root
        for part in parts.dropLast() {
            folder.appendPathComponent(String(part))
            let excluded: Bool
            if let known = packages[folder.path] {
                excluded = known
            } else {
                let v = try? folder.resourceValues(forKeys: [.isPackageKey, .isHiddenKey])
                excluded = v?.isPackage == true || (!showHidden && v?.isHidden == true)
                packages[folder.path] = excluded
            }
            if excluded { return false }
        }
        return true
    }

    // MARK: Spotlight

    /// Name enthält den ganzen Suchbegriff, oder der Inhalt enthält alle Wörter (als Wortanfang).
    static func expression(_ query: String, contents: Bool) -> String {
        func quoted(_ s: String) -> String {
            var r = ""
            for c in s {
                if "\\\"*?'".contains(c) { r.append("\\") }
                r.append(c)
            }
            return r
        }
        let name = "kMDItemFSName == \"*\(quoted(query))*\"cd"
        let words = query.split(whereSeparator: \.isWhitespace).map { "kMDItemTextContent == \"\(quoted(String($0)))*\"cdw" }
        guard contents, !words.isEmpty else { return name }
        return "(\(name)) || (\(words.joined(separator: " && ")))"
    }

    private static func runSpotlight(_ expression: String, _ folder: String) -> [String] {
        guard let query = MDQueryCreate(kCFAllocatorDefault, expression as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(query, [folder] as CFArray, 0)
        MDQuerySetMaxCount(query, limit)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        return (0..<MDQueryGetResultCount(query)).compactMap { i in
            guard let raw = MDQueryGetResultAtIndex(query, i) else { return nil }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            return MDItemCopyAttribute(item, kMDItemPath) as? String
        }
    }

    private static func realPath(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }
}
