import AppKit
import XCTest
@testable import FinderX

/// Fensterkopf mit Seitenleisten-Knopf, Seitenleiste über die volle Höhe und schmale Fenster.
final class WindowLayoutTests: XCTestCase {
    private var wc: BrowserWindowController!
    private var window: NSWindow { wc.window! }

    override func setUp() {
        _ = NSApplication.shared
        useTestPreferences()
        wc = BrowserWindowController(url: URL(fileURLWithPath: "/usr"))
        settle()
    }

    override func tearDown() {
        wc.browser.tearDown()
        wc = nil
    }

    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { ($0 as? T).map { [$0] } ?? views(type, in: $0) }
    }

    func testHeaderHasSidebarButton() throws {
        XCTAssertEqual(window.toolbar?.items.map(\.itemIdentifier), [.toggleSidebar, .sidebarTrackingSeparator])
        XCTAssertEqual(wc.browser.sidebar.view.frame.height, window.frame.height, accuracy: 1, "reicht bis zum oberen Rand")
    }

    func testBackgroundIsSlightlyTranslucent() throws {
        Backdrop.apply(to: window, reduceTransparency: false)
        let color = try XCTUnwrap(window.backgroundColor.usingColorSpace(.sRGB))
        XCTAssertEqual(color.alphaComponent, Backdrop.opacity, accuracy: 0.01)
        XCTAssertFalse(window.isOpaque)
        Backdrop.apply(to: window, reduceTransparency: true)
        XCTAssertEqual(window.backgroundColor.usingColorSpace(.sRGB)?.alphaComponent, 1)
        XCTAssertTrue(window.isOpaque)
    }

    /// macOS sucht das Ziel des Knopfs entlang dieser Kette. Ein Teilbereich, der sein eigener Delegate war, lief dabei endlos.
    func testSidebarButtonFindsTheTab() {
        var responder: NSResponder? = wc.browser.fileList.view
        while let r = responder, !r.responds(to: #selector(BrowserViewController.toggleSidebar(_:))) { responder = r.nextResponder }
        XCTAssertNotNil(responder)
        responder?.tryToPerform(#selector(BrowserViewController.toggleSidebar(_:)), with: nil)
        XCTAssertFalse(Preferences.showSidebar)
        XCTAssertTrue(wc.browser.sidebarItem.isCollapsed)
        responder?.tryToPerform(#selector(BrowserViewController.toggleSidebar(_:)), with: nil)
        XCTAssertTrue(Preferences.showSidebar)
        XCTAssertFalse(wc.browser.sidebarItem.isCollapsed)
    }

    func testRibbonGivesWayInNarrowWindows() throws {
        func ribbon() throws -> (width: CGFloat, end: CGFloat, labels: Int) {
            let bar = try XCTUnwrap(views(CommandBar.self, in: window.contentView!).first)
            let buttons = views(RibbonButton.self, in: bar).filter { !$0.isHidden }
            return (bar.bounds.width, buttons.map { $0.convert($0.bounds, to: bar).maxX }.max() ?? 0,
                    buttons.filter { b in views(NSTextField.self, in: b).allSatisfy { !$0.isHidden } }.count)
        }
        for (width, labels) in [(1300.0, 12...12), (1100, 12...12), (900, 1...11), (640, 0...3), (1300, 12...12)] {
            window.setContentSize(NSSize(width: width, height: 600))
            settle()
            XCTAssertEqual(window.frame.width, width, accuracy: 1)
            XCTAssertFalse(wc.browser.sidebarItem.isCollapsed, "bei \(width)")
            let r = try ribbon()
            XCTAssertLessThanOrEqual(r.end, r.width, "Knöpfe abgeschnitten bei \(width)")
            XCTAssertTrue(labels.contains(r.labels), "\(r.labels) Beschriftungen bei \(width)")
            let address = try XCTUnwrap(views(AddressBar.self, in: window.contentView!).first)
            XCTAssertGreaterThanOrEqual(address.frame.width, 180, "Adressleiste bei \(width)")
        }
    }
}
