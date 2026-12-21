import AppKit

/// Offene Fenster und Tabs, damit sie nach einem Neustart wieder da sind.
struct Session: Codable, Equatable {
    struct Window: Codable, Equatable {
        var tabs: [String]
        var selected: Int
        var frame: String
    }
    var windows: [Window]

    /// Lässt Ordner weg, die es nicht mehr gibt (gelöscht, Laufwerk nicht angeschlossen).
    func onlyExisting(_ exists: (String) -> Bool = Session.isFolder) -> Session {
        Session(windows: windows.compactMap { w in
            let kept = w.tabs.indices.filter { exists(w.tabs[$0]) }
            guard !kept.isEmpty else { return nil }
            // Der ausgewählte Tab bleibt es; fehlt er, rückt der nächste davor nach.
            let selected = max(0, kept.filter { $0 <= w.selected }.count - 1)
            return Window(tabs: kept.map { w.tabs[$0] }, selected: selected, frame: w.frame)
        })
    }

    static func isFolder(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}

extension WindowManager {
    /// Merkt sich den Stand kurz nach einer Änderung (gebündelt).
    func sessionChanged() {
        sessionDirty = true
        saveSoon()
    }

    private func saveSoon() {
        guard !savePending else { return }
        savePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            savePending = false
            saveSession()
        }
    }

    /// Vor dem Schließen eines Tabs: noch nicht gesicherte Änderungen festhalten.
    func sessionWillClose() {
        // Beim Schließen eines ganzen Fensters gehen die Tabs einzeln zu; gesichert wird nur vor dem ersten.
        let now = Date()
        if sessionDirty, now.timeIntervalSince(lastClose) > 1 { saveSession() }
        lastClose = now
    }

    /// Nach dem Schließen eines Tabs. War es der letzte, bleibt der vorherige Stand erhalten
    /// (sonst wäre nach dem Schließen des Fensters nichts mehr zum Wiederherstellen da).
    func sessionDidClose() {
        saveSoon()
    }

    func saveSession() {
        sessionDirty = false
        guard let session = currentSession() else { return }
        Preferences.session = session
    }

    func currentSession() -> Session? {
        var seen: Set<ObjectIdentifier> = []
        var result: [Session.Window] = []
        let front = frontController?.window
        var frontIndex: Int?
        for wc in controllers where !wc.isClosing {
            guard let window = wc.window, !seen.contains(ObjectIdentifier(window)) else { continue }
            let group = window.tabbedWindows ?? [window]
            let tabs = group.compactMap { $0.windowController as? BrowserWindowController }.filter { !$0.isClosing }
            group.forEach { seen.insert(ObjectIdentifier($0)) }
            guard !tabs.isEmpty else { continue }
            let active = window.tabGroup?.selectedWindow ?? window
            if let front, group.contains(front) { frontIndex = result.count }
            result.append(Session.Window(tabs: tabs.map { $0.browser.currentURL.path },
                                         selected: tabs.firstIndex { $0.window === active } ?? 0,
                                         frame: NSStringFromRect(active.frame)))
        }
        guard !result.isEmpty else { return nil }
        // Das vorderste Fenster zuletzt, damit es beim Wiederherstellen wieder vorn liegt.
        if let frontIndex { result.append(result.remove(at: frontIndex)) }
        return Session(windows: result)
    }

    /// Stellt die letzte Sitzung wieder her. `false`, wenn es nichts wiederherzustellen gibt.
    func restoreSession(_ saved: Session? = Preferences.session) -> Bool {
        guard let session = saved?.onlyExisting(), !session.windows.isEmpty else { return false }
        for w in session.windows {
            let first = newWindow(url: URL(fileURLWithPath: w.tabs[0], isDirectory: true))
            let frame = NSRectFromString(w.frame)
            // Nur übernehmen, wenn der Bildschirm von damals noch da ist.
            if frame.width > 100, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
                first.window?.setFrame(frame, display: false)
            }
            var tabs = [first]
            for path in w.tabs.dropFirst() {
                tabs.append(newTab(from: tabs[tabs.count - 1], url: URL(fileURLWithPath: path, isDirectory: true), select: false))
            }
            tabs[min(max(0, w.selected), tabs.count - 1)].window?.makeKeyAndOrderFront(nil)
        }
        return true
    }
}
