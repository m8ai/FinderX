import AppKit

/// App-weite Einstellungen. Änderungen werden per Notification an alle Tabs verteilt.
enum Preferences {
    static let didChange = Notification.Name("FinderXPreferencesDidChange")
    static var defaults = UserDefaults.standard // in Tests durch einen eigenen Speicher ersetzt

    static var showHidden: Bool {
        get { defaults.bool(forKey: "showHidden") }
        set { defaults.set(newValue, forKey: "showHidden"); notify() }
    }

    /// Dateiendungen anzeigen. Wird beim Sortieren sehr oft gefragt, daher zwischengespeichert.
    static var showExtensions: Bool = defaults.object(forKey: "showExtensions") as? Bool ?? true {
        didSet { defaults.set(showExtensions, forKey: "showExtensions"); notify() }
    }

    /// Beim Start Fenster und Tabs der letzten Sitzung öffnen (sonst den Startordner).
    static var restoresSession: Bool {
        get { defaults.object(forKey: "restoresSession") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "restoresSession"); notify() }
    }

    /// Neue Tabs zeigen den Startordner statt des aktuellen Ordners.
    static var newTabsOpenStartFolder: Bool {
        get { defaults.bool(forKey: "newTabsOpenStartFolder") }
        set { defaults.set(newValue, forKey: "newTabsOpenStartFolder"); notify() }
    }

    /// Ordner für neue Fenster. Gibt es ihn (gerade) nicht, gilt der Benutzerordner.
    static var startFolder: URL {
        get {
            if let path = defaults.string(forKey: "startFolder"), Session.isFolder(path) {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return FileManager.default.homeDirectoryForCurrentUser
        }
        set { defaults.set(newValue.path, forKey: "startFolder"); notify() }
    }

    /// Die Suche mit Enter findet auch Dateien, in deren Inhalt der Begriff steht (über Spotlight).
    static var searchesContents: Bool {
        get { defaults.object(forKey: "searchesContents") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "searchesContents"); notify() }
    }

    static var didSuggestFullDiskAccess: Bool {
        get { defaults.bool(forKey: "didSuggestFullDiskAccess") }
        set { defaults.set(newValue, forKey: "didSuggestFullDiskAccess") }
    }

    static let columnsDidChange = Notification.Name("FinderXColumnsDidChange")

    /// Spalten der Detailansicht, für alle Ordner gleich.
    static var columns: [ColumnState] {
        get {
            let saved = defaults.data(forKey: "columns").flatMap { try? JSONDecoder().decode([ColumnState].self, from: $0) }
            return ColumnState.complete(saved ?? [])
        }
        set {
            guard newValue != columns else { return }
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "columns")
            NotificationCenter.default.post(name: columnsDidChange, object: nil)
        }
    }

    static var computeFolderSizes: Bool {
        get { defaults.object(forKey: "computeFolderSizes") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "computeFolderSizes"); notify() }
    }

    static var showPreviewPane: Bool {
        get { defaults.bool(forKey: "showPreviewPane") }
        set { defaults.set(newValue, forKey: "showPreviewPane"); notify() }
    }

    static var showSidebar: Bool {
        get { defaults.object(forKey: "showSidebar") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showSidebar"); notify() }
    }

    /// Vom Nutzer an den Schnellzugriff angeheftete Ordner.
    static var pinnedFolders: [URL] {
        get {
            (defaults.stringArray(forKey: "pinnedFolders") ?? []).map { URL(fileURLWithPath: $0) }
        }
        set {
            defaults.set(newValue.map(\.path), forKey: "pinnedFolders")
            notify()
        }
    }

    /// Ansicht pro Ordner (wie im Explorer); unbekannte Ordner bekommen die zuletzt gewählte.
    static func viewMode(for url: URL) -> ViewMode {
        let dict = defaults.dictionary(forKey: "viewModes") as? [String: String] ?? [:]
        let raw = dict[url.path] ?? defaults.string(forKey: "defaultViewMode") ?? ""
        return ViewMode(rawValue: raw) ?? .details
    }

    static func setViewMode(_ mode: ViewMode, for url: URL) {
        var dict = defaults.dictionary(forKey: "viewModes") as? [String: String] ?? [:]
        dict[url.path] = mode.rawValue
        if dict.count > 1000 { dict.removeValue(forKey: dict.keys.first!) }
        defaults.set(dict, forKey: "viewModes")
        defaults.set(mode.rawValue, forKey: "defaultViewMode")
    }

    /// Gruppierung pro Ordner; ohne eigene Wahl gibt es keine Gruppen.
    static func grouping(for url: URL) -> Grouping {
        let dict = defaults.dictionary(forKey: "groupings") as? [String: String] ?? [:]
        return dict[url.path].flatMap(Grouping.init) ?? .none
    }

    static func setGrouping(_ grouping: Grouping, for url: URL) {
        var dict = defaults.dictionary(forKey: "groupings") as? [String: String] ?? [:]
        dict[url.path] = grouping == .none ? nil : grouping.rawValue
        if dict.count > 1000 { dict.removeValue(forKey: dict.keys.first!) }
        defaults.set(dict, forKey: "groupings")
    }

    static var lastWindowFrame: NSRect? {
        get { defaults.string(forKey: "lastWindowFrame").map(NSRectFromString) }
        set { defaults.set(newValue.map(NSStringFromRect), forKey: "lastWindowFrame") }
    }

    static var session: Session? {
        get { defaults.data(forKey: "session").flatMap { try? JSONDecoder().decode(Session.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "session") }
    }

    private static func notify() {
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
