import AppKit

/// Hält alle Fenster/Tabs am Leben und erzeugt neue.
final class WindowManager {
    static let shared = WindowManager()
    private(set) var controllers: [BrowserWindowController] = []
    var sessionDirty = false
    var savePending = false
    var lastClose = Date.distantPast

    private struct ClosedTab {
        let url: URL
        let history: BrowserViewController.History
        /// Stelle in der Tab-Leiste und ein Fenster, das damals daneben lag.
        let index: Int
        weak var neighbor: BrowserWindowController?
    }
    private var closedTabs: [ClosedTab] = []

    var hasOpenWindow: Bool { controllers.contains { !$0.isClosing } }

    var canReopenTab: Bool { !closedTabs.isEmpty }

    func rememberClosed(_ wc: BrowserWindowController) {
        let tabs = (wc.window?.tabbedWindows ?? []).compactMap { $0.windowController as? BrowserWindowController }
        closedTabs.append(ClosedTab(url: wc.browser.currentURL, history: wc.browser.history,
                                    index: tabs.firstIndex { $0 === wc } ?? 0,
                                    neighbor: tabs.first { $0 !== wc && !$0.isClosing }))
        if closedTabs.count > 25 { closedTabs.removeFirst() }
    }

    /// Öffnet den zuletzt geschlossenen Tab wieder, an seiner alten Stelle und mit seinem Verlauf.
    @objc func reopenClosedTab(_ sender: Any?) {
        while let tab = closedTabs.popLast() {
            guard Session.isFolder(tab.url.path) else { continue } // Ordner inzwischen weg: den davor versuchen
            let wc: BrowserWindowController
            if let host = tab.neighbor.flatMap({ $0.isClosing ? nil : $0 }) ?? frontController, let window = host.window {
                wc = BrowserWindowController(url: tab.url)
                controllers.append(wc)
                let tabs = window.tabbedWindows ?? [window]
                if tab.index < tabs.count {
                    tabs[tab.index].addTabbedWindow(wc.window!, ordered: .below)
                } else {
                    tabs[tabs.count - 1].addTabbedWindow(wc.window!, ordered: .above)
                }
                wc.window?.makeKeyAndOrderFront(nil)
            } else {
                wc = newWindow(url: tab.url)
            }
            wc.browser.history = tab.history
            return
        }
        NSSound.beep()
    }

    var frontController: BrowserWindowController? {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.windowController as? BrowserWindowController
            ?? controllers.last
    }

    @discardableResult
    func newWindow(url: URL?) -> BrowserWindowController {
        let wc = BrowserWindowController(url: url ?? Preferences.startFolder)
        controllers.append(wc)
        if let frame = Preferences.lastWindowFrame, let window = wc.window {
            window.setFrame(frame, display: false)
            if let front = frontController, front !== wc, let fw = front.window {
                window.setFrameTopLeftPoint(window.cascadeTopLeft(from: fw.frame))
            }
        } else {
            wc.window?.center()
        }
        wc.showWindow(nil)
        wc.ensureTabBarVisible()
        return wc
    }

    @discardableResult
    func newTab(from existing: BrowserWindowController, url: URL?, select: Bool = true) -> BrowserWindowController {
        let url = url ?? existing.browser.currentURL
        let wc = BrowserWindowController(url: url)
        controllers.append(wc)
        guard let host = existing.window, let window = wc.window else { return wc }
        host.addTabbedWindow(window, ordered: .above)
        if select {
            window.makeKeyAndOrderFront(nil)
        } else {
            host.makeKeyAndOrderFront(nil)
        }
        return wc
    }

    func remove(_ wc: BrowserWindowController) {
        controllers.removeAll { $0 === wc }
        sessionDidClose()
    }
}

private extension NSWindow {
    func cascadeTopLeft(from frame: NSRect) -> NSPoint {
        NSPoint(x: frame.minX + 24, y: frame.maxY - 24)
    }
}

/// Ein Fenster = ein Tab. macOS fasst die Fenster über `tabbingIdentifier` zu Tabs zusammen.
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let browser: BrowserViewController
    private(set) var isClosing = false

    init(url: URL) {
        browser = BrowserViewController(initialURL: url)
        let window = BrowserWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.minSize = NSSize(width: 640, height: 380)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "FinderXBrowser"
        window.contentViewController = browser
        window.setContentSize(NSSize(width: 1100, height: 680))
        super.init(window: window)
        window.delegate = self
        // Die Leiste im Fensterkopf trägt nur den Knopf für die Seitenleiste. Mit ihr reicht die Seitenleiste
        // bis zum oberen Rand, und die Fensterknöpfe liegen darin.
        let toolbar = NSToolbar(identifier: "FinderXToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        Backdrop.apply(to: window)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        window.acceptFileDrops()
        browser.titleDidChange = { [weak window] title, url in
            window?.title = title
            window?.representedURL = url
            WindowManager.shared.sessionChanged()
        }
        browser.updateTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func displayOptionsChanged(_ note: Notification) {
        if let window { Backdrop.apply(to: window) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    /// Beide Elemente liefert macOS selbst. Ohne diese Methode bleibt die Leiste aber leer.
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? { nil }

    /// Wie unter Windows 11: Die Tab-Leiste ist immer sichtbar, auch bei nur einem Tab.
    func ensureTabBarVisible() {
        guard let window, let group = window.tabGroup else { return }
        if !group.isTabBarVisible { window.toggleTabBar(nil) }
    }

    /// Wird vom "+"-Knopf der Tab-Leiste und von ⌘T aufgerufen.
    override func newWindowForTab(_ sender: Any?) {
        WindowManager.shared.newTab(from: self, url: Preferences.newTabsOpenStartFolder ? Preferences.startFolder
                                                                                        : browser.currentURL)
    }

    @objc func newTab(_ sender: Any?) {
        newWindowForTab(sender)
    }

    func windowWillClose(_ notification: Notification) {
        WindowManager.shared.sessionWillClose()
        isClosing = true
        if let frame = window?.frame { Preferences.lastWindowFrame = frame }
        browser.tearDown()
        // Erst nach dem Schließen freigeben.
        DispatchQueue.main.async { WindowManager.shared.remove(self) }
    }

    /// Alle Fenster teilen sich einen Rückgängig-Verlauf für Dateioperationen.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        FileUndoManager.shared
    }

    func windowDidBecomeKey(_ notification: Notification) {
        WindowManager.shared.sessionChanged() // anderer Tab oder anderes Fenster ausgewählt
    }

    func windowDidMove(_ notification: Notification) {
        WindowManager.shared.sessionChanged()
    }

    func windowDidResize(_ notification: Notification) {
        WindowManager.shared.sessionChanged()
        if let frame = window?.frame { Preferences.lastWindowFrame = frame }
    }
}
