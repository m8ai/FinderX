import AppKit

/// Ein gemeinsamer Rückgängig-Verlauf für alle Fenster und Tabs (wie im Explorer).
final class FileUndoManager: UndoManager {
    static let shared = FileUndoManager()

    override func undoMenuTitle(forUndoActionName actionName: String) -> String {
        actionName.isEmpty ? "Widerrufen" : "Widerrufen: \(actionName)"
    }

    override func redoMenuTitle(forUndoActionName actionName: String) -> String {
        actionName.isEmpty ? "Wiederholen" : "Wiederholen: \(actionName)"
    }
}

/// Registriert Dateioperationen als rückgängig machbar.
/// Alles lässt sich auf "Elemente zurückverschieben" zurückführen:
/// Umbenennen/Verschieben = zurückverschieben, Löschen = aus dem Papierkorb zurückholen,
/// Kopieren/Neu anlegen = Ergebnis in den Papierkorb legen.
enum FileUndo {
    private final class Target {}
    private static let target = Target()

    struct Move {
        let from: URL
        let to: URL
    }

    /// Die Elemente liegen jetzt bei `to`. Rückgängig verschiebt sie nach `from` zurück.
    static func registerMoves(_ moves: [Move], name: String) {
        guard !moves.isEmpty else { return }
        let um = FileUndoManager.shared
        um.registerUndo(withTarget: target) { _ in
            let back = perform(moves.map { Move(from: $0.to, to: $0.from) })
            registerMoves(back, name: name) // landet automatisch im Wiederholen-Verlauf
        }
        um.setActionName(name)
    }

    /// Die Elemente wurden neu erzeugt (Kopie, neuer Ordner, ZIP). Rückgängig legt sie in den Papierkorb.
    static func registerCreated(_ urls: [URL], name: String) {
        guard !urls.isEmpty else { return }
        let um = FileUndoManager.shared
        um.registerUndo(withTarget: target) { _ in
            var moves: [Move] = []
            var errors: [String] = []
            for url in urls {
                var result: NSURL?
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                    if let r = result as URL? { moves.append(Move(from: url, to: r)) }
                } catch {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if !errors.isEmpty { FileOps.showError(errors.joined(separator: "\n"), window: NSApp.keyWindow) }
            registerMoves(moves, name: name)
        }
        um.setActionName(name)
    }

    /// Führt Verschiebungen aus; gibt die erfolgreichen zurück.
    private static func perform(_ moves: [Move]) -> [Move] {
        let fm = FileManager.default
        var done: [Move] = []
        var errors: [String] = []
        for m in moves {
            do {
                if fm.fileExists(atPath: m.to.path) && m.to.path.lowercased() != m.from.path.lowercased() {
                    throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteFileExistsError, userInfo: [
                        NSLocalizedDescriptionKey: "Am ursprünglichen Ort gibt es bereits „\(m.to.lastPathComponent)“."])
                }
                try fm.createDirectory(at: m.to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileOps.move(m.from, to: m.to)
                done.append(m)
            } catch {
                errors.append("\(m.from.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !errors.isEmpty { FileOps.showError(errors.joined(separator: "\n"), window: NSApp.keyWindow) }
        return done
    }
}
