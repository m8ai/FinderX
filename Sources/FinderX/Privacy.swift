import AppKit

/// Von macOS geschützte Ordner. Schon das Lesen löst dort eine Zugriffsfrage aus.
/// FinderX liest sie deshalb nur, wenn der Nutzer sie selbst öffnet, nie nebenbei (z. B. für Ordnergrößen).
enum Privacy {
    /// Mit Festplattenvollzugriff fragt macOS nicht mehr nach einzelnen Ordnern. In Tests ersetzt.
    static var hasFullDiskAccess: Bool = checkFullDiskAccess()

    /// Diese Datei darf nur öffnen, wer Vollzugriff hat; der Versuch löst keine Frage aus. Gelesen wird nichts.
    private static func checkFullDiskAccess() -> Bool {
        let path = home + "/Library/Application Support/com.apple.TCC/TCC.db"
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    /// Der Nutzer könnte den Zugriff gerade in den Systemeinstellungen geändert haben.
    static func recheck() {
        let now = checkFullDiskAccess()
        guard now != hasFullDiskAccess else { return }
        hasFullDiskAccess = now
        NotificationCenter.default.post(name: Preferences.didChange, object: nil)
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    /// Würde das Durchlaufen dieses Ordners eine Zugriffsfrage auslösen, die der Nutzer nicht erwartet?
    static func wouldAsk(toMeasure url: URL, home: String = Privacy.home) -> Bool {
        guard !hasFullDiskAccess else { return false }
        let path = url.standardizedFileURL.path
        // Der Ordner selbst oder ein geschützter Ordner darin
        let guarded = ["Desktop", "Documents", "Downloads", "Pictures", "Music", "Movies", "Library"].map { home + "/" + $0 }
            + ["/Volumes"]
        let prefix = path == "/" ? "/" : path + "/"
        if guarded.contains(where: { $0 == path || $0.hasPrefix(prefix) }) { return true }
        // Mediatheken und die Daten anderer Apps bleiben auch innerhalb eines erlaubten Ordners geschützt.
        if ["Library", "Music", "Movies"].contains(where: { path.hasPrefix(home + "/" + $0 + "/") }) { return true }
        return ["photoslibrary", "musiclibrary", "tvlibrary"].contains(url.pathExtension.lowercased())
    }

    static func openSystemSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(u)
        }
    }

    /// Einmaliger Hinweis beim ersten Start ohne Vollzugriff.
    static func suggestFullDiskAccessOnce() {
        guard !hasFullDiskAccess, !Preferences.didSuggestFullDiskAccess else { return }
        Preferences.didSuggestFullDiskAccess = true
        let alert = NSAlert()
        alert.messageText = "Einmal erlauben statt immer wieder gefragt werden"
        alert.informativeText = """
        macOS fragt für Dokumente, Downloads, Schreibtisch, Fotos und andere Ordner jeweils einzeln nach. \
        Mit „Festplattenvollzugriff“ für FinderX entfallen diese Fragen.

        In den Systemeinstellungen FinderX einschalten und die App danach neu starten. \
        Das geht auch später über die Einstellungen (⌘,).
        """
        alert.addButton(withTitle: "Systemeinstellungen öffnen")
        alert.addButton(withTitle: "Später")
        if alert.runModal() == .alertFirstButtonReturn { openSystemSettings() }
    }
}
