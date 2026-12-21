import AppKit

/// Zwischenablage für Dateien mit Windows-Semantik: Ausschneiden + Einfügen = Verschieben.
/// Die Dateien landen als normale Datei-URLs auf der System-Zwischenablage,
/// dadurch funktioniert Kopieren/Einfügen auch zwischen FinderX und dem Finder.
final class FileClipboard {
    static var shared = FileClipboard() // in Tests durch eine eigene Zwischenablage ersetzt
    static let didChange = Notification.Name("FinderXClipboardDidChange")

    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) { self.pasteboard = pasteboard }

    private var cutURLs: Set<URL> = []
    private var cutChangeCount = -1

    func copy(_ urls: [URL]) {
        write(urls)
        cutURLs = []
        notify()
    }

    func cut(_ urls: [URL]) {
        write(urls)
        cutURLs = Set(urls.map(\.standardizedFileURL))
        cutChangeCount = pasteboard.changeCount
        notify()
    }

    /// Ausschneiden gilt nur, solange niemand sonst etwas in die Zwischenablage gelegt hat.
    var isCut: Bool { !cutURLs.isEmpty && pasteboard.changeCount == cutChangeCount }

    func isMarkedAsCut(_ url: URL) -> Bool {
        isCut && cutURLs.contains(url.standardizedFileURL)
    }

    var urls: [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self],
                                options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    private var canPasteCache: (changeCount: Int, value: Bool)?

    /// Wird bei jeder Auswahländerung gefragt: Ergebnis pro Zwischenablage-Stand merken.
    var canPaste: Bool {
        let count = pasteboard.changeCount
        if let c = canPasteCache, c.changeCount == count { return c.value }
        let value = pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        canPasteCache = (count, value)
        return value
    }

    /// Nach dem Einfügen ausgeschnittener Dateien wird die Zwischenablage geleert (wie unter Windows).
    func finishCut() {
        cutURLs = []
        pasteboard.clearContents()
        notify()
    }

    private func write(_ urls: [URL]) {
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
