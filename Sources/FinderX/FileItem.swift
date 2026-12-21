import AppKit
import UniformTypeIdentifiers

/// Ein Eintrag in der Dateiliste.
final class FileItem {
    let url: URL
    /// Tatsächlicher Dateiname auf der Platte.
    let name: String
    /// Angezeigter Name (bei Ordnern der lokalisierte, z. B. "Dokumente").
    let displayName: String
    let isDirectory: Bool
    let isPackage: Bool
    let isSymlink: Bool
    let isHidden: Bool
    let modified: Date?
    let created: Date?
    let fileSize: Int64?
    let typeDescription: String
    let contentType: UTType?
    /// Asynchron berechnete Ordnergröße.
    var folderSize: Int64?

    /// Ordner, in den man hineinnavigieren kann (Pakete wie .app zählen als Datei).
    var isFolder: Bool { isDirectory && !isPackage }

    var sizeForSorting: Int64 { isDirectory ? (folderSize ?? -1) : (fileSize ?? 0) }

    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
        .contentModificationDateKey, .creationDateKey, .fileSizeKey,
        .localizedTypeDescriptionKey, .localizedNameKey, .contentTypeKey,
    ]
    private static let resourceKeySet = Set(resourceKeys)

    init(url: URL) {
        self.url = url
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
        typeDescription = v?.localizedTypeDescription ?? (dir ? "Ordner" : "Datei")
        contentType = v?.contentType
        if dir, let localized = v?.localizedName, !localized.isEmpty {
            displayName = localized
        } else {
            displayName = name
        }
    }

    var icon: NSImage { IconCache.shared.icon(for: self) }

    /// Liest den Inhalt eines Ordners.
    static func load(directory: URL, showHidden: Bool) throws -> [FileItem] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: resourceKeys,
            options: showHidden ? [] : [.skipsHiddenFiles]
        )
        return urls.map(FileItem.init)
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

    static func elements(_ n: Int) -> String {
        n == 1 ? "1 Element" : "\(n) Elemente"
    }

    /// Anzeigename eines Pfades (lokalisiert, Volumes mit Namen).
    static func displayName(_ url: URL) -> String {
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
