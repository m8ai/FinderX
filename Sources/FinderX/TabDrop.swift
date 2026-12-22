import AppKit

/// Fenster, das Dateien auf seinen Tabs annimmt: Ablegen legt sie in den Ordner des Tabs,
/// kurzes Verweilen wechselt zu ihm (dann kann man in einen Unterordner ablegen).
/// macOS bietet dafür keine Schnittstelle. Die Tab-Leiste nimmt selbst keine Dateien an,
/// deshalb landen solche Ziehvorgänge beim Fenster.
final class BrowserWindow: NSWindow, NSDraggingDestination {
    private weak var hovered: BrowserWindowController?
    private var springTimer: Timer?

    /// Vor dem Schließen merken: Danach gehört das Fenster nicht mehr zur Tab-Leiste und seine Stelle ist unbekannt.
    override func close() {
        if let wc = windowController as? BrowserWindowController, !wc.isClosing { WindowManager.shared.rememberClosed(wc) }
        super.close()
    }

    func acceptFileDrops() { registerForDraggedTypes([.fileURL]) }

    /// Die Tabs dieses Fensters mit ihrer Lage in Fensterkoordinaten, von links nach rechts.
    /// Leer, wenn sich die Lage nicht zuverlässig bestimmen lässt.
    func tabRects() -> [(controller: BrowserWindowController, rect: NSRect)] {
        guard let tabs = tabbedWindows, let frameView = contentView?.superview else { return [] }
        var buttons: [NSView] = []
        func search(_ view: NSView) {
            if view === contentView || view.isHidden { return }
            if String(describing: type(of: view)) == "NSTabButton" { buttons.append(view); return }
            view.subviews.forEach(search)
        }
        search(frameView)
        let rects = buttons.map { $0.convert($0.bounds, to: nil) }.sorted { $0.minX < $1.minX }
        let controllers = tabs.compactMap { $0.windowController as? BrowserWindowController }
        guard rects.count == tabs.count, controllers.count == tabs.count else { return [] }
        return Array(zip(controllers, rects))
    }

    private func target(_ info: NSDraggingInfo) -> BrowserWindowController? {
        tabRects().first { $0.rect.contains(info.draggingLocation) }?.controller
    }

    private func operation(_ info: NSDraggingInfo, _ target: BrowserWindowController?) -> NSDragOperation {
        guard let dir = target?.browser.dropDirectory else { return [] }
        return DropHelper.operation(for: info, into: dir)
    }

    private func hover(_ controller: BrowserWindowController?) {
        guard controller !== hovered else { return }
        springTimer?.invalidate()
        springTimer = nil
        hovered?.window?.tab.attributedTitle = nil
        hovered = controller
        guard let controller, let window = controller.window else { return }
        window.tab.attributedTitle = NSAttributedString(string: window.title, attributes: [
            .foregroundColor: NSColor.controlAccentColor,
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .bold),
        ])
        guard window !== self else { return }
        let timer = Timer(timeInterval: 0.8, repeats: false) { [weak self, weak window] _ in
            self?.hover(nil)
            window?.makeKeyAndOrderFront(nil)
        }
        springTimer = timer
        RunLoop.main.add(timer, forMode: .common) // auch während des Ziehens
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let target = target(sender)
        hover(target)
        return operation(sender, target)
    }

    func draggingExited(_ sender: NSDraggingInfo?) { hover(nil) }
    func draggingEnded(_ sender: NSDraggingInfo) { hover(nil) }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let target = target(sender)
        hover(nil)
        guard let dir = target?.browser.dropDirectory,
              let visible = windowController as? BrowserWindowController else { return false }
        // Über den sichtbaren Tab ausführen, damit Rückfragen und Fortschritt zu sehen sind.
        // Der Ziel-Tab bemerkt die neuen Dateien selbst.
        return visible.browser.performDrop(sender, into: dir)
    }
}
