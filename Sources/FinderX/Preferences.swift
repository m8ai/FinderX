import AppKit

/// App-weite Einstellungen. Änderungen werden per Notification an alle Tabs verteilt.
enum Preferences {
    static let didChange = Notification.Name("FinderXPreferencesDidChange")
    private static let defaults = UserDefaults.standard

    static var showHidden: Bool {
        get { defaults.bool(forKey: "showHidden") }
        set { defaults.set(newValue, forKey: "showHidden"); notify() }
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
