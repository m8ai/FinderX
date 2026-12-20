import AppKit
import QuickLookThumbnailing

/// Ansichten wie im Explorer: Extra große / große / mittelgroße Symbole und Details.
enum ViewMode: String, CaseIterable {
    case extraLarge, large, medium, details

    var title: String {
        switch self {
        case .extraLarge: "Extra große Symbole"
        case .large: "Große Symbole"
        case .medium: "Mittelgroße Symbole"
        case .details: "Details"
        }
    }

    var symbol: String {
        switch self {
        case .extraLarge: "square.grid.2x2"
        case .large: "square.grid.3x2"
        case .medium: "square.grid.3x3"
        case .details: "list.bullet"
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .extraLarge: 160
        case .large: 96
        case .medium: 48
        case .details: 16
        }
    }

    var itemSize: NSSize {
        NSSize(width: max(iconSize + 40, 104), height: iconSize + 52)
    }

    /// Strg+Mausrad: eine Stufe größer oder kleiner.
    func step(bigger: Bool) -> ViewMode {
        let order: [ViewMode] = [.details, .medium, .large, .extraLarge]
        let i = order.firstIndex(of: self)!
        return order[max(0, min(order.count - 1, i + (bigger ? 1 : -1)))]
    }
}

/// Vorschaubilder (Bilder, PDFs, Videos …) über QuickLook, mit Zwischenspeicher.
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()
    private var pending: Set<String> = []

    /// Liefert sofort ein Bild (Vorschau oder Symbol) und meldet ein besseres später über `completion`.
    func image(for item: FileItem, size: CGFloat, scale: CGFloat,
               completion: @escaping (NSImage) -> Void) -> NSImage {
        let icon = IconCache.shared.icon(for: item.url, size: size)
        guard !item.isDirectory, size >= 48 else { return icon }
        let key = "\(item.url.path)|\(Int(size))|\(item.modified?.timeIntervalSince1970 ?? 0)" as NSString
        if let img = cache.object(forKey: key) { return img }
        guard !pending.contains(key as String) else { return icon }
        pending.insert(key as String)
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: size, height: size),
                                                   scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            let image = rep?.nsImage
            DispatchQueue.main.async {
                self.pending.remove(key as String)
                // Auch "keine Vorschau" merken, damit nicht ständig neu angefragt wird.
                self.cache.setObject(image ?? icon, forKey: key)
                if let image { completion(image) }
            }
        }
        return icon
    }
}

/// Eine Kachel in der Symbolansicht.
final class FileIconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FileIconItem")
    private(set) var url: URL?
    private let icon = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var iconWidth: NSLayoutConstraint!
    private var iconHeight: NSLayoutConstraint!

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 6

        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .center
        label.font = .systemFont(ofSize: 12)
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byWordWrapping
        label.cell?.truncatesLastVisibleLine = true
        label.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(icon)
        v.addSubview(label)

        iconWidth = icon.widthAnchor.constraint(equalToConstant: 48)
        iconHeight = icon.heightAnchor.constraint(equalToConstant: 48)
        NSLayoutConstraint.activate([
            iconWidth, iconHeight,
            icon.topAnchor.constraint(equalTo: v.topAnchor, constant: 6),
            icon.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            label.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 4),
            label.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
        ])
        view = v
        imageView = icon
        textField = label
    }

    func configure(_ item: FileItem, iconSize: CGFloat, dimmed: Bool, scale: CGFloat) {
        url = item.url
        iconWidth.constant = iconSize
        iconHeight.constant = iconSize
        label.stringValue = item.displayName
        label.toolTip = item.name
        view.alphaValue = dimmed ? 0.5 : 1
        let url = item.url
        icon.image = ThumbnailCache.shared.image(for: item, size: iconSize, scale: scale) { [weak self] img in
            guard let self, self.url == url else { return }
            self.icon.image = img
        }
        updateBackground()
    }

    func setDimmed(_ dimmed: Bool) { view.alphaValue = dimmed ? 0.5 : 1 }

    override var isSelected: Bool {
        didSet { updateBackground() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateBackground()
    }

    private func updateBackground() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = isSelected
                ? NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor
                : NSColor.clear.cgColor
        }
    }
}

/// Sammlungsansicht mit denselben Tasten wie die Detailansicht.
final class FileCollectionView: NSCollectionView {
    weak var controller: FileListController?
    private(set) var clickedIndex = -1
    private var typeBuffer = ""
    private var lastTyped = Date.distantPast
    private var zoomAccumulator: CGFloat = 0

    override func keyDown(with event: NSEvent) {
        guard let controller, let browser = controller.browser else { super.keyDown(with: event); return }
        if FileKeys.handle(event, browser: browser, list: controller) { return }

        // Tippen springt zum passenden Namen (wie in der Detailansicht).
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods.isEmpty, let chars = event.characters, !chars.isEmpty,
           chars.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(.punctuationCharacters).contains($0) }) {
            if Date().timeIntervalSince(lastTyped) > 1 { typeBuffer = "" }
            lastTyped = Date()
            typeBuffer += chars.lowercased()
            if let i = controller.items.firstIndex(where: { $0.displayName.lowercased().hasPrefix(typeBuffer) }) {
                controller.setSelection([i], scroll: true)
            }
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, let ip = indexPathForItem(at: p) {
            controller?.setSelection([ip.item], scroll: false)
            controller?.browser?.openSelection(nil)
            return
        }
        super.mouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.buttonNumber == 2, let ip = indexPathForItem(at: p), let item = controller?.items[ip.item], item.isFolder {
            controller?.browser?.openTab(item.url, inBackground: true)
        } else {
            super.otherMouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: p) {
            clickedIndex = ip.item
            if !selectionIndexPaths.contains(ip) { controller?.setSelection([ip.item], scroll: false) }
        } else {
            clickedIndex = -1
            controller?.setSelection([], scroll: false)
        }
        return super.menu(for: event)
    }

    /// Strg/⌘ + Mausrad ändert die Symbolgröße.
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.control) || event.modifierFlags.contains(.command) {
            zoomAccumulator += event.scrollingDeltaY
            if abs(zoomAccumulator) > 12 {
                controller?.zoom(bigger: zoomAccumulator > 0)
                zoomAccumulator = 0
            }
            return
        }
        super.scrollWheel(with: event)
    }
}

/// Gemeinsame Windows-Tastenbelegung für Detail- und Symbolansicht.
enum FileKeys {
    /// Gibt true zurück, wenn die Taste behandelt wurde.
    static func handle(_ event: NSEvent, browser: BrowserViewController, list: FileListController) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Strg-Kürzel wie unter Windows (⌘-Varianten laufen über die Menüleiste).
        if flags.contains(.control) && !flags.contains(.command) {
            let shift = flags.contains(.shift)
            if shift {
                // Strg+Umschalt+1/2/3/6: Ansicht wechseln (wie im Explorer)
                let modes: [UInt16: ViewMode] = [18: .extraLarge, 19: .large, 20: .medium, 22: .details]
                if let mode = modes[event.keyCode] { browser.applyViewMode(mode); return true }
            }
            switch chars {
            case "c" where shift: browser.copyPath(nil); return true
            case "c": browser.copy(nil); return true
            case "x": browser.cut(nil); return true
            case "v": browser.paste(nil); return true
            case "a": list.selectAllItems(); return true
            case "n" where shift: browser.newFolder(nil); return true
            case "n": WindowManager.shared.newWindow(url: browser.currentURL); return true
            case "t": browser.openTab(browser.currentURL, inBackground: false); return true
            case "w": list.view.window?.performClose(nil); return true
            case "l": browser.focusAddressBar(nil); return true
            case "e", "f": browser.focusSearch(nil); return true
            case "r": browser.refresh(nil); return true
            default: break
            }
        }

        switch event.keyCode {
        case 36, 76: // Return / Enter
            if flags.contains(.option) { browser.showProperties(nil) } else { browser.openSelection(nil) }
            return true
        case 120: browser.renameSelection(nil); return true                         // F2
        case 99: browser.focusSearch(nil); return true                              // F3
        case 118: browser.focusAddressBar(nil); return true                         // F4
        case 96: browser.refresh(nil); return true                                  // F5
        case 117:                                                                   // Entf
            if flags.contains(.shift) { browser.deletePermanently(nil) } else { browser.moveToTrash(nil) }
            return true
        case 51 where flags.isEmpty: browser.goBack(nil); return true               // Backspace = Zurück
        case 49 where flags.isEmpty: list.toggleQuickLook(); return true            // Leertaste = Vorschau
        case 2 where flags == .option: browser.focusAddressBar(nil); return true    // Alt+D
        case 126 where flags.contains(.option): browser.goUp(nil); return true      // Alt+↑
        case 123 where flags.contains(.option): browser.goBack(nil); return true    // Alt+←
        case 124 where flags.contains(.option): browser.goForward(nil); return true // Alt+→
        case 125 where flags.contains(.command): browser.openSelection(nil); return true // ⌘↓
        default: return false
        }
    }
}
