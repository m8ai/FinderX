import AppKit
import XCTest
@testable import FinderX

/// Beenden während laufender Dateivorgänge, mit echten Kopien in einem Wegwerf-Ordner.
final class QuitTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var asked: [[String]] = []
    private var answer = QuitGuard.Choice.stay
    private var quits = 0
    private var errors: [String] = []

    override func setUpWithError() throws {
        _ = NSApplication.shared
        useTestPreferences()
        root = try makeTestFolder()
        for d in ["von", "nach", "auch"] { try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
        for i in 0..<3 { try Data("Datei \(i)".utf8).write(to: root.appendingPathComponent("von/\(i).txt")) }
        let (ask, terminate, trash, report, conflict) = (QuitGuard.ask, QuitGuard.terminate, FileOps.moveToTrash, FileOps.reportError,
                                                           FileOps.resolveConflict)
        QuitGuard.ask = { [unowned self] in asked.append($0); return answer }
        QuitGuard.terminate = { [unowned self] in quits += 1 }
        FileOps.reportError = { [unowned self] in errors.append($0) }
        FileOps.resolveConflict = { _, _ in XCTFail("Unerwarteter Konflikt"); return (.skip, true) } // nie ein echter Dialog
        addTeardownBlock { QuitGuard.ask = ask; QuitGuard.terminate = terminate; FileOps.moveToTrash = trash; FileOps.reportError = report; FileOps.resolveConflict = conflict }
        FileUndoManager.shared.removeAllActions()
    }

    override func tearDown() { FileUndoManager.shared.removeAllActions() }

    private var sources: [URL] { (0..<3).map { root.appendingPathComponent("von/\($0).txt") } }
    private func names(_ dir: String) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(dir).path)) ?? []).sorted()
    }

    /// Startet eine Kopie. Der Abschluss läuft erst, wenn der Test den Main-Thread freigibt; bis dahin gilt sie als laufend.
    private func startCopy(to dir: String = "nach", _ completion: @escaping ([URL]) -> Void = { _ in }) {
        FileOps.transfer(sources, into: root.appendingPathComponent(dir), move: false, window: nil, completion: completion)
    }

    private func settle() { waitFor { ProgressPanel.running.isEmpty }; RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }

    func testQuitsAtOnceWhenIdle() {
        XCTAssertEqual(QuitGuard.shouldTerminate(), .terminateNow)
        XCTAssertTrue(asked.isEmpty)
    }

    func testFinishesFirstThenQuits() {
        answer = .finishFirst
        var quitsAtCompletion = -1
        startCopy { [unowned self] _ in quitsAtCompletion = quits }
        startCopy(to: "auch") // zweiter Vorgang wartet
        XCTAssertEqual(QuitGuard.shouldTerminate(), .terminateCancel)
        XCTAssertEqual(asked.first?.count, 2)
        XCTAssertTrue(asked.first?.first?.contains("3 Elemente werden nach „nach“ kopiert") ?? false, "\(asked)")
        settle()
        XCTAssertEqual(quitsAtCompletion, 0)
        XCTAssertEqual(quits, 1)
        XCTAssertEqual(names("nach").count + names("auch").count, 6)
        XCTAssertEqual(errors, [])
        XCTAssertEqual(QuitGuard.shouldTerminate(), .terminateNow)
    }

    func testCancelsCleanlyThenQuits() {
        answer = .cancelJobs
        // Belegt die Warteschlange, damit die Kopie beim Abbrechen sicher noch nicht angefangen hat.
        let gate = DispatchSemaphore(value: 0)
        FileOps.moveToTrash = { _ in gate.wait(); return nil }
        FileOps.trash([root.appendingPathComponent("von/gibt-es-nicht")], window: nil) {}
        startCopy()
        XCTAssertEqual(QuitGuard.shouldTerminate(), .terminateCancel)
        gate.signal()
        settle()
        XCTAssertEqual(quits, 1)
        XCTAssertEqual(names("nach"), [])
        XCTAssertEqual(names("von").count, 3)
        XCTAssertEqual(errors, [])
    }

    func testStayKeepsRunning() {
        let window = WindowManager.shared.newWindow(url: root)
        defer { window.window?.close(); RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        startCopy()
        // Erst "Fertigstellen und beenden", dann umentschieden
        answer = .finishFirst
        XCTAssertEqual(QuitGuard.shouldTerminate(), .terminateCancel)
        answer = .stay
        XCTAssertEqual(QuitGuard.shouldTerminate(), .terminateCancel)
        settle()
        XCTAssertEqual(quits, 0)
        XCTAssertEqual(names("nach").count, 3)
    }

    func testQuestionOffersThreeWays() {
        let alert = QuitGuard.question(["3 Elemente werden kopiert"])
        XCTAssertEqual(alert.buttons.map(\.title), ["Fertigstellen und beenden", "Abbrechen und beenden", "Nicht beenden"])
        XCTAssertEqual(alert.buttons[0].keyEquivalent, "\r")
        XCTAssertEqual(alert.buttons[2].keyEquivalent, "\u{1b}")
    }
}
