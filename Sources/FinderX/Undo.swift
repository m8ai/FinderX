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

    /// Die Elemente liegen jetzt bei `to`. Rückgängig verschiebt sie nach `from` zurück,
    /// in umgekehrter Reihenfolge (erst das neue Element weg, dann das ersetzte zurück).
    static func registerMoves(_ moves: [Move], name: String) {
        guard !moves.isEmpty else { return }
        Trash.remember(moves)
        let um = FileUndoManager.shared
        um.registerUndo(withTarget: target) { _ in
            let back = perform(moves.reversed().map { Move(from: $0.to, to: $0.from) })
            registerMoves(back, name: name) // landet automatisch im Wiederholen-Verlauf
        }
        um.setActionName(name)
    }

    /// Die Elemente wurden neu erzeugt (Kopie, neuer Ordner, ZIP). Rückgängig legt sie in den Papierkorb
    /// und holt die dabei ersetzten Elemente (`replaced`) zurück.
    static func registerCreated(_ urls: [URL], replaced: [Move] = [], name: String) {
        guard !urls.isEmpty else { return }
        Trash.remember(replaced)
        let um = FileUndoManager.shared
        um.registerUndo(withTarget: target) { _ in
            var moves: [Move] = []
            var errors: [String] = []
            for url in urls {
                do {
                    if let r = try FileOps.moveToTrash(url) { moves.append(Move(from: url, to: r)) }
                } catch {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if !errors.isEmpty { FileOps.showError(errors.joined(separator: "\n"), window: NSApp.keyWindow) }
            moves += perform(replaced.map { Move(from: $0.to, to: $0.from) })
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
                // Papierkorb nicht direkt beschreiben, sondern das System das machen lassen.
                if Trash.contains(m.to) {
                    if let r = try FileOps.moveToTrash(m.from) { done.append(Move(from: m.from, to: r)) }
                    continue
                }
                if FileOps.exists(m.to) && m.to.path.lowercased() != m.from.path.lowercased() {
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
