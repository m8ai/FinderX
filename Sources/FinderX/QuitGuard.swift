import AppKit

/// Beenden, während noch Dateien kopiert, verschoben, gelöscht oder gepackt werden: erst nachfragen.
/// Sonst bricht der Vorgang mittendrin ab, und am Ziel bleibt eine unvollständige Datei liegen.
enum QuitGuard {
    enum Choice { case finishFirst, cancelJobs, stay }

    // Austauschbar für die Tests.
    static var ask: ([String]) -> Choice = presentQuestion
    static var terminate: () -> Void = { NSApp.terminate(nil) }

    private static var quitsWhenDone = false

    /// Gewartet wird nicht mit `.terminateLater`: Das würde das Fortschrittsfenster samt "Abbrechen" sperren.
    static func shouldTerminate() -> NSApplication.TerminateReply {
        guard !ProgressPanel.running.isEmpty else { return .terminateNow }
        let choice = ask(ProgressPanel.running.map(\.title))
        quitsWhenDone = false
        if choice == .stay {
            // Wurde das letzte Fenster geschlossen, kommt es zurück.
            if !WindowManager.shared.hasOpenWindow, !WindowManager.shared.restoreSession() {
                WindowManager.shared.newWindow(url: nil)
            }
            return .terminateCancel
        }
        // Inzwischen fertig geworden, während die Frage offen war
        guard !ProgressPanel.running.isEmpty else { return .terminateNow }
        quitsWhenDone = true
        if choice == .cancelJobs { ProgressPanel.running.forEach { $0.cancelPressed() } }
        return .terminateCancel
    }

    /// Ein Vorgang ist zu Ende. War es der letzte und soll beendet werden, dann jetzt.
    static func jobEnded() {
        guard quitsWhenDone, ProgressPanel.running.isEmpty else { return }
        quitsWhenDone = false
        DispatchQueue.main.async { terminate() }
    }

    static func question(_ jobs: [String]) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = jobs.count == 1 ? "Es läuft noch ein Vorgang." : "Es laufen noch \(jobs.count) Vorgänge."
        let shown = jobs.prefix(5).joined(separator: "\n") + (jobs.count > 5 ? "\n… und \(jobs.count - 5) weitere" : "")
        alert.informativeText = shown + "\n\nBeim Abbrechen bleibt erhalten, was schon fertig ist. Angefangene Kopien werden entfernt."
        alert.addButton(withTitle: "Fertigstellen und beenden")
        alert.addButton(withTitle: "Abbrechen und beenden").hasDestructiveAction = true
        alert.addButton(withTitle: "Nicht beenden").keyEquivalent = "\u{1b}"
        return alert
    }

    private static func presentQuestion(_ jobs: [String]) -> Choice {
        NSApp.activate()
        switch question(jobs).runModal() {
        case .alertFirstButtonReturn: return .finishFirst
        case .alertSecondButtonReturn: return .cancelJobs
        default: return .stay
        }
    }
}
