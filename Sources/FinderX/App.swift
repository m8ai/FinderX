import AppKit

@main
@MainActor
struct FinderXMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var pendingOpenURLs: [URL] = []
    private var didLaunch = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        NSWindow.allowsAutomaticWindowTabbing = true
        didLaunch = true
        // Letzte Sitzung wiederherstellen; übergebene Ordner kommen als weitere Tabs dazu.
        let restored = Preferences.restoresSession && WindowManager.shared.restoreSession()
        if !pendingOpenURLs.isEmpty {
            openURLs(pendingOpenURLs)
            pendingOpenURLs = []
        } else if !restored {
            WindowManager.shared.newWindow(url: nil)
        }
        NSApp.activate()
        DispatchQueue.main.async { Privacy.suggestFullDiskAccessOnce() }
    }

    func applicationDidBecomeActive(_ notification: Notification) { Privacy.recheck() }

    func applicationWillTerminate(_ notification: Notification) {
        WindowManager.shared.saveSession()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        QuitGuard.shouldTerminate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Ein Fortschrittsfenster allein zählt nicht.
        if !flag || !WindowManager.shared.hasOpenWindow { WindowManager.shared.newWindow(url: nil) }
        return true
    }

    /// Ordner, die aufs Dock-Symbol gezogen oder per `open -a FinderX` übergeben werden.
    func application(_ application: NSApplication, open urls: [URL]) {
        if didLaunch { openURLs(urls) } else { pendingOpenURLs.append(contentsOf: urls) }
    }

    private func openURLs(_ urls: [URL]) {
        for url in urls {
            var dir = url
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                dir = url.deletingLastPathComponent()
            }
            if let existing = WindowManager.shared.frontController {
                WindowManager.shared.newTab(from: existing, url: dir)
            } else {
                WindowManager.shared.newWindow(url: dir)
            }
        }
    }

    @objc func newWindow(_ sender: Any?) {
        WindowManager.shared.newWindow(url: nil)
    }

    @objc func reopenClosedTab(_ sender: Any?) { WindowManager.shared.reopenClosedTab(sender) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(reopenClosedTab(_:)) || WindowManager.shared.canReopenTab
    }

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.showWindow(sender)
    }

    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "FinderX",
            .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            .credits: NSAttributedString(string: "Ein schlanker Dateimanager im Stil des Windows Explorers."),
        ])
    }
}
