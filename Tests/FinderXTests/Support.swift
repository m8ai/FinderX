import AppKit
import XCTest
@testable import FinderX

/// Einstellungen nur im Speicher: Ein eigener UserDefaults-Bereich ließe je Test eine Datei in ~/Library zurück.
private final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
}

extension XCTestCase {
    /// Eigene, leere Einstellungen: unabhängig vom Mac und von parallel laufenden Tests.
    func useTestPreferences() {
        let previous = Preferences.defaults
        Preferences.defaults = MemoryDefaults()
        Preferences.showExtensions = true
        addTeardownBlock {
            Preferences.showExtensions = true
            Preferences.defaults = previous
        }
    }

    func makeTestFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinderXTests-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func waitFor(_ seconds: TimeInterval = 5, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
}
