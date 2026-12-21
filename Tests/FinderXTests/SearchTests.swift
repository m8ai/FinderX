import AppKit
import XCTest
@testable import FinderX

final class SearchTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var original: ((String, String) -> [String])!

    override func setUpWithError() throws {
        useTestPreferences()
        root = try makeTestFolder()
        original = FolderSearch.spotlight
        for d in ["sub", "Paket.app/Contents", ".geheim", "versteckt"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        for f in ["Rechnung 1.txt", "sub/rechnung 2.pdf", "sub/brief.txt", "sub/anderes.txt", "Paket.app/Contents/rechnung.txt",
                  ".geheim/rechnung.txt", "versteckt/rechnung.txt"] {
            try Data("x".utf8).write(to: root.appendingPathComponent(f))
        }
        var hidden = root.appendingPathComponent("versteckt")
        var v = URLResourceValues()
        v.isHidden = true
        try hidden.setResourceValues(v)
    }

    override func tearDown() { FolderSearch.spotlight = original }

    private func search(_ query: String, showHidden: Bool = false, contents: Bool = true) -> ([String], FolderSearch.Summary?) {
        var found: [String] = []
        var summary: FolderSearch.Summary?
        let s = FolderSearch(root: root, query: query, showHidden: showHidden, contents: contents,
                             onItems: { found += $0.map(\.url.path) }, onFinish: { summary = $0 })
        s.start()
        waitFor { summary != nil }
        return (found.map { String($0.dropFirst(root.path.count + 1)) }.sorted(), summary)
    }

    /// Beide Quellen zusammen: nichts doppelt, nichts Ausgeblendetes, nichts Veraltetes.
    func testMergesSpotlightAndWalk() {
        FolderSearch.spotlight = { [root] _, folder in
            XCTAssertTrue(folder.hasSuffix(root!.path)) // echter Pfad: /private/var statt /var
            return ["sub/rechnung 2.pdf", "sub/brief.txt", "Paket.app/Contents/rechnung.txt", ".geheim/rechnung.txt",
                    "versteckt/rechnung.txt", "geloescht rechnung.txt"].map { folder + "/" + $0 } + ["/etc/hosts", folder]
        }
        let (found, summary) = search("rechnung")
        XCTAssertEqual(found, ["Rechnung 1.txt", "sub/brief.txt", "sub/rechnung 2.pdf"])
        XCTAssertEqual(summary, .init(count: 3, contentOnly: 1, limited: false))

        let (all, _) = search("rechnung", showHidden: true)
        XCTAssertEqual(all, [".geheim/rechnung.txt", "Rechnung 1.txt", "sub/brief.txt", "sub/rechnung 2.pdf", "versteckt/rechnung.txt"])
    }

    func testFindsNamesWithoutSpotlight() {
        FolderSearch.spotlight = { _, _ in [] }
        XCTAssertEqual(search("RECHNUNG").0, ["Rechnung 1.txt", "sub/rechnung 2.pdf"])
    }

    func testCancelledSearchReportsNothing() {
        FolderSearch.spotlight = { _, folder in Thread.sleep(forTimeInterval: 0.2); return [folder + "/sub/brief.txt"] }
        var calls = 0
        let s = FolderSearch(root: root, query: "rechnung", showHidden: false, contents: true,
                             onItems: { _ in calls += 1 }, onFinish: { _ in calls += 1 })
        s.start()
        s.cancel()
        waitFor(0.5) { false }
        XCTAssertEqual(calls, 0)
    }

    func testExpression() {
        XCTAssertEqual(FolderSearch.expression("a", contents: false), #"kMDItemFSName == "*a*"cd"#)
        XCTAssertEqual(FolderSearch.expression("a b", contents: true),
                       #"(kMDItemFSName == "*a b*"cd) || (kMDItemTextContent == "a*"cdw && kMDItemTextContent == "b*"cdw)"#)
        XCTAssertEqual(FolderSearch.expression(#"x"*\"#, contents: false), ##"kMDItemFSName == "*x\"\*\\*"cd"##)
    }

    /// Spotlight muss jeden Ausdruck verstehen, auch mit Sonderzeichen (sonst bliebe die Suche still leer).
    func testExpressionsAreValid() {
        for q in ["a", "a b", #"x"*\"#, "it's", "100%?", "(a) || b", "ä $time", "=="] {
            XCTAssertNotNil(MDQueryCreate(nil, FolderSearch.expression(q, contents: true) as CFString, nil, nil), q)
        }
    }
}
