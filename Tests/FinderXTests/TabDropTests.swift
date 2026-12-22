import AppKit
import XCTest
@testable import FinderX

/// Dateien auf Tabs ziehen, mit echten Fenstern und einem nachgestellten Ziehvorgang.
final class TabDropTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var tabs: [BrowserWindowController] = []

    private final class Drag: NSObject, NSDraggingInfo {
        var draggingLocation = NSPoint.zero
        let draggingPasteboard = NSPasteboard.withUniqueName()
        var draggingDestinationWindow: NSWindow?
        var draggingSourceOperationMask: NSDragOperation = [.copy, .move]
        var draggedImageLocation = NSPoint.zero
        var draggedImage: NSImage?
        var draggingSource: Any?
        var draggingSequenceNumber = 1
        var draggingFormation = NSDraggingFormation.default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight = NSSpringLoadingHighlight.none
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        func resetSpringLoading() {}
    }

    override func setUpWithError() throws {
        _ = NSApplication.shared
        NSWindow.allowsAutomaticWindowTabbing = true
        useTestPreferences()
        root = try makeTestFolder()
        for d in ["a", "b", "c"] { try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
        try Data("x".utf8).write(to: root.appendingPathComponent("a/datei.txt"))
        FileUndoManager.shared.removeAllActions()
        let wm = WindowManager.shared
        tabs = [wm.newWindow(url: root.appendingPathComponent("a"))]
        for d in ["b", "c"] { tabs.append(wm.newTab(from: tabs.last!, url: root.appendingPathComponent(d), select: false)) }
        tabs[0].window?.makeKeyAndOrderFront(nil)
        waitFor { (self.tabs[0].window as! BrowserWindow).tabRects().count == 3 }
        // Neue Tabs gleiten animiert an ihren Platz; erst messen, wenn sie stehen.
        var last: [NSRect] = []
        waitFor {
            let now = (self.tabs[0].window as! BrowserWindow).tabRects().map(\.rect)
            defer { last = now; RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            return now == last
        }
        try XCTSkipIf((tabs[0].window as! BrowserWindow).tabRects().count != 3, "keine Tab-Leiste (ohne Bildschirm?)")
    }

    override func tearDown() {
        tabs.forEach { $0.close() }
        tabs = []
        waitFor { WindowManager.shared.controllers.isEmpty }
        FileUndoManager.shared.removeAllActions()
    }

    private func drag(over tab: Int) -> (BrowserWindow, Drag) {
        let window = tabs[0].window as! BrowserWindow
        let d = Drag()
        d.draggingPasteboard.writeObjects([root.appendingPathComponent("a/datei.txt") as NSURL])
        let rect = window.tabRects()[tab].rect
        d.draggingLocation = NSPoint(x: rect.midX, y: rect.midY)
        return (window, d)
    }

    func testDropMovesFileIntoTabFolder() {
        let (window, d) = drag(over: 2)
        XCTAssertEqual(window.tabRects().map { $0.controller.browser.currentURL.lastPathComponent }, ["a", "b", "c"])
        XCTAssertEqual(window.draggingEntered(d), .move)
        XCTAssertNotNil(tabs[2].window?.tab.attributedTitle)
        // Die Hervorhebung darf die Tabs nicht verschieben, sonst landet die Datei im Nachbar-Tab.
        let before = window.tabRects().map(\.rect)
        waitFor(0.4) { false }
        XCTAssertEqual(window.tabRects().map(\.rect), before)
        XCTAssertTrue(window.performDragOperation(d))
        waitFor { self.tabs[2].browser.fileList.items.count == 1 && self.tabs[0].browser.fileList.items.isEmpty }
        XCTAssertEqual(tabs[2].browser.fileList.items.map(\.name), ["datei.txt"])
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("a/datei.txt").path))
        XCTAssertNil(tabs[2].window?.tab.attributedTitle)
        FileUndoManager.shared.undo()
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("a/datei.txt").path))
    }

    func testOwnTabAndOutsideAreRefused() {
        let (window, d) = drag(over: 0)
        XCTAssertEqual(window.draggingEntered(d), []) // liegt schon dort
        d.draggingLocation = NSPoint(x: 300, y: 300)
        XCTAssertEqual(window.draggingUpdated(d), [])
        XCTAssertFalse(window.performDragOperation(d))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("a/datei.txt").path))
    }

    func testHoveringSwitchesTab() {
        let (window, d) = drag(over: 1)
        _ = window.draggingEntered(d)
        XCTAssertTrue(window.tabGroup?.selectedWindow === window)
        waitFor(3) { window.tabGroup?.selectedWindow === self.tabs[1].window }
        XCTAssertTrue(window.tabGroup?.selectedWindow === tabs[1].window)
        XCTAssertNil(tabs[1].window?.tab.attributedTitle)
    }

    private func order() -> [String] {
        (tabs[0].window?.tabbedWindows ?? []).compactMap { ($0.windowController as? BrowserWindowController)?.browser.currentURL.lastPathComponent }
    }

    func testClosedTabReturnsToItsPlaceWithHistory() throws {
        let wm = WindowManager.shared
        XCTAssertEqual(order(), ["a", "b", "c"])
        tabs[1].browser.navigate(to: root)
        waitFor { self.tabs[1].browser.currentURL.path == self.root.path }
        let closed = tabs.remove(at: 1)
        closed.close()
        waitFor { wm.controllers.count == 2 }
        XCTAssertEqual(order(), ["a", "c"])
        XCTAssertTrue(wm.canReopenTab)
        wm.reopenClosedTab(nil)
        let reopened = try XCTUnwrap(wm.controllers.last)
        tabs.append(reopened)
        XCTAssertEqual(order(), ["a", root.lastPathComponent, "c"])
        waitFor { !reopened.browser.fileList.items.isEmpty }
        reopened.browser.goBack(nil)
        waitFor { reopened.browser.currentURL.lastPathComponent == "b" }
        XCTAssertEqual(reopened.browser.currentURL.lastPathComponent, "b")
    }

    func testDeletedFolderIsSkippedWhenReopening() throws {
        let wm = WindowManager.shared
        let (b, c) = (tabs[1], tabs[2])
        tabs.removeLast(2)
        b.close()
        waitFor { wm.controllers.count == 2 }
        c.close() // zuletzt geschlossen, aber sein Ordner verschwindet
        waitFor { wm.controllers.count == 1 }
        try fm.removeItem(at: root.appendingPathComponent("c"))
        wm.reopenClosedTab(nil)
        tabs.append(try XCTUnwrap(wm.controllers.last))
        XCTAssertEqual(order(), ["a", "b"])
    }

    /// Umsortierte Tabs bleiben auch in der gespeicherten Sitzung in dieser Reihenfolge.
    func testSessionFollowsTabOrder() {
        let window = tabs[0].window!, moved = tabs[2].window!
        window.tabGroup?.removeWindow(moved)
        window.addTabbedWindow(moved, ordered: .below)
        XCTAssertEqual(order(), ["c", "a", "b"])
        XCTAssertEqual(WindowManager.shared.currentSession()?.windows.last?.tabs.map { ($0 as NSString).lastPathComponent }, ["c", "a", "b"])
    }
}
