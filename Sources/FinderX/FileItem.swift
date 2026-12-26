import AppKit
import UniformTypeIdentifiers

/// Ein Eintrag in der Dateiliste.
final class FileItem {
    let url: URL
    /// Tatsächlicher Dateiname auf der Platte.
    let name: String
    /// Name ohne bekannte Dateiendung bzw. der lokalisierte Ordnername (z. B. "Dokumente").
    private let shortName: String
    /// Stand auf der Platte beim Einlesen; daran erkennt `load`, ob sich ein Eintrag geändert hat.
    private let stamp: Stamp?
    let isDirectory: Bool
    let isPackage: Bool
    let isSymlink: Bool
    let isHidden: Bool
    let modified: Date?
    let created: Date?
    let fileSize: Int64?
    let typeDescription: String
    let contentType: UTType?
    /// Im Papierkorb: wo das Element vorher lag. Wird nur gesetzt, bevor die Liste den Eintrag kennt.
    var origin: URL?
    /// Asynchron berechnete Ordnergröße.
    var folderSize: Int64?

    /// Angezeigter Name. Dateiendungen lassen sich in den Einstellungen ausblenden.
    var displayName: String { isDirectory || !Preferences.showExtensions ? shortName : name }

    /// War die Datei beim Einlesen vorhanden?
    var exists: Bool { stamp != nil }

    /// Inhalt der Spalte "Ordner" bzw. "Ursprünglicher Ort".
    var shownFolder: String {
        if let origin { return origin.deletingLastPathComponent().path }
        return Trash.contains(url) ? "Unbekannt" : url.deletingLastPathComponent().path
    }

    var fileExtension: String { isFolder ? "" : url.pathExtension }

    /// Ordner, in den man hineinnavigieren kann (Pakete wie .app zählen als Datei).
    var isFolder: Bool { isDirectory && !isPackage }

    var sizeForSorting: Int64 { isDirectory ? (folderSize ?? -1) : (fileSize ?? 0) }

    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
        .contentModificationDateKey, .creationDateKey, .fileSizeKey, .contentTypeKey,
    ]
    private static let resourceKeySet = Set(resourceKeys)

    init(url: URL) {
        self.url = url
        stamp = Stamp(url) // vor den Eigenschaften: Ändert sich dazwischen etwas, wird später neu gelesen
        let v = try? url.resourceValues(forKeys: Self.resourceKeySet)
        name = url.lastPathComponent
        isSymlink = v?.isSymbolicLink ?? false
        var dir = v?.isDirectory ?? false
        if isSymlink {
            // Symlinks auf Ordner wie Ordner behandeln.
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) { dir = isDir.boolValue }
        }
        isDirectory = dir
        isPackage = v?.isPackage ?? false
        isHidden = v?.isHidden ?? name.hasPrefix(".")
        modified = v?.contentModificationDate
        created = v?.creationDate
        fileSize = dir ? nil : (v?.fileSize).map(Int64.init)
        contentType = v?.contentType
        typeDescription = TypeNames.shared.name(for: url, type: contentType) ?? (dir ? "Ordner" : "Datei")
        // Der lokalisierte Name ist teuer und nur bei Ordnern anders als der Dateiname.
        if dir, let localized = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName, !localized.isEmpty {
            shortName = localized
        } else if !dir, let type = contentType, !type.isDynamic, !url.pathExtension.isEmpty {
            shortName = (name as NSString).deletingPathExtension
        } else {
            shortName = name
        }
    }

    var icon: NSImage { IconCache.shared.icon(for: self) }

    /// Liest den Inhalt eines Ordners. Einträge aus `known` (demselben Ordner), die sich auf der Platte
    /// nicht geändert haben, werden wiederverwendet: Das spart fast die ganze Arbeit und zeigt der Liste,
    /// welche Zeilen gleich geblieben sind.
    static func load(directory: URL, showHidden: Bool, reusing known: [FileItem] = []) throws -> [FileItem] {
        if !known.isEmpty {
            let byName = Dictionary(known.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: showHidden ? [] : [.skipsHiddenFiles])
            return urls.map { url in
                if let old = byName[url.lastPathComponent], let stamp = old.stamp, stamp == Stamp(url) { return old }
                return FileItem(url: url)
            }
        }
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: resourceKeys,
            options: showHidden ? [] : [.skipsHiddenFiles]
        )
        return urls.map(FileItem.init)
    }
}

/// Typbeschreibungen ("JPEG-Bild"), je Dateityp nur einmal beim System erfragt: Das ist die teuerste Angabe.
private final class TypeNames: @unchecked Sendable {
    static let shared = TypeNames()
    private let lock = NSLock()
    private var names: [String: String] = [:]

    func name(for url: URL, type: UTType?) -> String? {
        guard let type else { return Self.ask(url) }
        let key = type.identifier + "|" + url.pathExtension.lowercased()
        lock.lock()
        let known = names[key]
        lock.unlock()
        if let known { return known }
        guard let name = Self.ask(url) else { return nil }
        lock.lock()
        names[key] = name
        lock.unlock()
        return name
    }

    private static func ask(_ url: URL) -> String? {
        (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription
    }
}

/// Kennwerte einer Datei aus lstat(2). `ctime` ändert sich bei jeder Änderung an Inhalt, Rechten oder Attributen.
private struct Stamp: Equatable {
    let device: dev_t, inode: ino_t, size: off_t
    let modified: Int, modifiedNano: Int, changed: Int, changedNano: Int
    /// Bei Symlinks zusätzlich die Art des Ziels (0, wenn es fehlt).
    let targetMode: mode_t

    init?(_ url: URL) {
        var st = stat(), target = stat()
        var isLink = false
        let ok = url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path, lstat(path, &st) == 0 else { return false }
            isLink = st.st_mode & S_IFMT == S_IFLNK
            if isLink { _ = stat(path, &target) }
            return true
        }
        guard ok else { return nil }
        device = st.st_dev; inode = st.st_ino; size = st.st_size
        modified = st.st_mtimespec.tv_sec; modifiedNano = st.st_mtimespec.tv_nsec
        changed = st.st_ctimespec.tv_sec; changedNano = st.st_ctimespec.tv_nsec
        targetMode = isLink ? target.st_mode : st.st_mode
    }
}

/// Zwischenspeicher für Dateisymbole (NSWorkspace-Abfragen sind nicht ganz billig).
final class IconCache {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()

    func icon(for url: URL, size: CGFloat = 16) -> NSImage {
        let key = "\(url.path)|\(Int(size))" as NSString
        if let img = cache.object(forKey: key) { return img }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: size, height: size)
        cache.setObject(img, forKey: key)
        return img
    }

    /// Symbol für einen Listeneintrag. Normale Dateien teilen sich das Symbol ihres Dateityps
    /// (eine Abfrage pro Typ statt pro Datei, wie im Explorer). Ordner, Pakete (.app),
    /// Aliasse und Symlinks behalten ihr eigenes Symbol.
    func icon(for item: FileItem, size: CGFloat = 16) -> NSImage {
        guard !item.isDirectory, !item.isSymlink, let type = item.contentType,
              !type.conforms(to: .aliasFile), !type.conforms(to: .application) else {
            return icon(for: item.url, size: size)
        }
        let key = "type:\(type.identifier)|\(Int(size))" as NSString
        if let img = cache.object(forKey: key) { return img }
        let img = NSWorkspace.shared.icon(for: type)
        img.size = NSSize(width: size, height: size)
        cache.setObject(img, forKey: key)
        return img
    }

    func invalidate(_ url: URL) {
        for size in [16, 48, 96, 160] { cache.removeObject(forKey: "\(url.path)|\(size)" as NSString) }
    }
}

enum Format {
    static let date: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("ddMMyyyyHHmm")
        return f
    }()

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Ohne Nachkommastellen, wo sie nicht mehr zählen (z. B. „124 GB“ freier Speicher).
    static func roundedSize(_ bytes: Int64) -> String {
        let gb: Int64 = 1_000_000_000
        return (10 * gb..<1000 * gb).contains(bytes) ? "\(bytes / gb) GB" : size(bytes)
    }

    static func elements(_ n: Int) -> String {
        n == 1 ? "1 Element" : "\(n) Elemente"
    }

    /// Anzeigename eines Pfades (lokalisiert, Volumes mit Namen).
    static func displayName(_ url: URL) -> String {
        if Trash.isRoot(url) { return "Papierkorb" }
        if url.path == "/" {
            return (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "Macintosh HD"
        }
        return FileManager.default.displayName(atPath: url.path)
    }
}

extension URL {
    /// Vergleichsschlüssel, der Symlinks im Elternpfad auflöst (/tmp == /private/tmp).
    var pathKey: String {
        deletingLastPathComponent().resolvingSymlinksInPath().path + "/" + lastPathComponent
    }
}

/// Berechnet `pathKey` für viele URLs, löst dabei jeden Elternordner nur einmal auf.
final class PathKeyResolver {
    private var parents: [String: String] = [:]

    func key(for url: URL) -> String {
        let parent = url.deletingLastPathComponent()
        let resolved: String
        if let r = parents[parent.path] {
            resolved = r
        } else {
            resolved = parent.resolvingSymlinksInPath().path
            parents[parent.path] = resolved
        }
        return resolved + "/" + url.lastPathComponent
    }
}
