import AppKit
import QuickLookThumbnailing

/// Ansichten wie im Explorer: Symbole, Liste, Details, Kacheln, Inhalt.
enum ViewMode: String, CaseIterable {
    case extraLarge, large, medium, list, details, tiles, content

    var title: String {
        switch self {
        case .extraLarge: "Extra große Symbole"
        case .large: "Große Symbole"
        case .medium: "Mittelgroße Symbole"
        case .list: "Liste"
        case .details: "Details"
        case .tiles: "Kacheln"
        case .content: "Inhalt"
        }
    }

    var symbol: String {
        switch self {
        case .extraLarge: "square.grid.2x2"
        case .large: "square.grid.3x2"
        case .medium: "square.grid.3x3"
        case .list: "list.bullet.indent"
        case .details: "list.bullet"
        case .tiles: "rectangle.grid.2x2"
        case .content: "list.bullet.rectangle"
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .extraLarge: 160
        case .large: 96
        case .medium: 48
        case .list, .details: 16
        case .tiles: 48
        case .content: 32
        }
    }

    /// Symbol über dem Namen (Symbolansichten) statt daneben (Liste, Kacheln, Inhalt).
    var isGrid: Bool { self == .extraLarge || self == .large || self == .medium }

    var itemSize: NSSize {
        switch self {
        case .list: NSSize(width: 240, height: 22)
        case .tiles: NSSize(width: 280, height: 64)
        case .content: NSSize(width: 600, height: 50)
        default: NSSize(width: max(iconSize + 40, 104), height: iconSize + 52)
        }
    }

    /// Windows-Kürzel Strg+Umschalt+Ziffer (Tastencodes der Zifferntasten).
    static let windowsShortcuts: [UInt16: ViewMode] = [
        18: .extraLarge, 19: .large, 20: .medium, 23: .list, 22: .details, 26: .tiles, 28: .content,
    ]

    /// Strg+Mausrad: eine Stufe größer oder kleiner (Reihenfolge wie im Explorer).
    func step(bigger: Bool) -> ViewMode {
        let order: [ViewMode] = [.content, .tiles, .details, .list, .medium, .large, .extraLarge]
        let i = order.firstIndex(of: self)!
        return order[max(0, min(order.count - 1, i + (bigger ? 1 : -1)))]
    }
}

/// Vorschaubilder (Bilder, PDFs, Videos …) über QuickLook, mit Zwischenspeicher.
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1500
        return c
    }()
    private var pending: Set<String> = []

    /// Liefert sofort ein Bild (Vorschau oder Symbol) und meldet ein besseres später über `completion`.
    func image(for item: FileItem, size: CGFloat, scale: CGFloat,
               completion: @escaping (NSImage) -> Void) -> NSImage {
        let icon = IconCache.shared.icon(for: item, size: size)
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

/// Eintrag in den Ansichten Liste, Kacheln und Inhalt: Symbol links, Text rechts daneben.
final class FileRowItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FileRowItem")
    private(set) var url: URL?
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let right = NSTextField(wrappingLabelWithString: "")
    private var iconWidth: NSLayoutConstraint!
    private var iconHeight: NSLayoutConstraint!
    /// Text reicht bis zur rechten Spalte ("Inhalt") oder bis zum Rand (Liste, Kacheln).
    private var textToRight: NSLayoutConstraint!
    private var textToEdge: NSLayoutConstraint!

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 4
        icon.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.cell?.isScrollable = false
        for l in [detail, right] {
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            l.maximumNumberOfLines = 2
        }
        right.alignment = .right
        right.setContentCompressionResistancePriority(.required, for: .horizontal)
        right.setContentHuggingPriority(.required, for: .horizontal)

        let texts = NSStackView(views: [titleLabel, detail])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        for x in [icon, texts, right] as [NSView] {
            x.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(x)
        }
        iconWidth = icon.widthAnchor.constraint(equalToConstant: 16)
        iconHeight = icon.heightAnchor.constraint(equalToConstant: 16)
        NSLayoutConstraint.activate([
            iconWidth, iconHeight,
            icon.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            texts.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            texts.centerYAnchor.constraint(equalTo: v.centerYAnchor),

            right.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -8),
            right.centerYAnchor.constraint(equalTo: v.centerYAnchor),
        ])
        textToRight = texts.trailingAnchor.constraint(equalTo: right.leadingAnchor, constant: -12)
        textToEdge = texts.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4)
        textToEdge.isActive = true
        texts.setHuggingPriority(.defaultLow, for: .horizontal)
        view = v
        imageView = icon
        textField = titleLabel
    }

    func configure(_ item: FileItem, mode: ViewMode, dimmed: Bool, scale: CGFloat) {
        url = item.url
        iconWidth.constant = mode.iconSize
        iconHeight.constant = mode.iconSize
        titleLabel.stringValue = item.displayName
        titleLabel.toolTip = item.name
        let size = (item.isDirectory ? item.folderSize : item.fileSize).map(Format.size)
        switch mode {
        case .tiles:
            detail.isHidden = false
            right.isHidden = true
            detail.stringValue = [item.typeDescription, size].compactMap { $0 }.joined(separator: "\n")
        case .content:
            detail.isHidden = false
            right.isHidden = false
            detail.stringValue = item.typeDescription
            right.stringValue = [item.modified.map { "Geändert: " + Format.date.string(from: $0) },
                                 size.map { "Größe: " + $0 }].compactMap { $0 }.joined(separator: "\n")
        default:
            detail.isHidden = true
            right.isHidden = true
        }
        // Erst lösen, dann setzen, damit sich die Regeln nie widersprechen.
        textToEdge.isActive = false
        textToRight.isActive = false
        (mode == .content ? textToRight : textToEdge)?.isActive = true
        view.alphaValue = dimmed ? 0.5 : 1
        let url = item.url
        icon.image = ThumbnailCache.shared.image(for: item, size: mode.iconSize, scale: scale) { [weak self] img in
            guard let self, self.url == url else { return }
            self.icon.image = img
        }
        updateBackground()
    }

    override var isSelected: Bool {
        didSet { updateBackground() }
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
    private(set) var clickedIndex: Int?
    private var typeBuffer = ""
    private var lastTyped = Date.distantPast
    private var zoomAccumulator: CGFloat = 0

    /// Bei "Inhalt" füllen die Zeilen die volle Breite: Layout bei Breitenänderung neu berechnen.
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged, controller?.mode == .content { collectionViewLayout?.invalidateLayout() }
    }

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
        if event.clickCount == 2, let index = index(at: p) {
            controller?.setSelection([index], scroll: false)
            controller?.browser?.openSelection(nil)
            return
        }
        super.mouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.buttonNumber == 2, let index = index(at: p), let item = controller?.items[index], item.isFolder {
            controller?.browser?.openTab(item.url, inBackground: true)
        } else {
            super.otherMouseDown(with: event)
        }
    }

    private func index(at point: NSPoint) -> Int? {
        indexPathForItem(at: point).flatMap { controller?.index(of: $0) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        clickedIndex = index(at: p)
        if let clickedIndex {
            if controller?.selectedIndexes.contains(clickedIndex) == false { controller?.setSelection([clickedIndex], scroll: false) }
        } else {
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
                if let mode = ViewMode.windowsShortcuts[event.keyCode] { browser.applyViewMode(mode); return true }
            }
            switch chars {
            case "c" where shift: browser.copyPath(nil); return true
            case "c": browser.copy(nil); return true
            case "x": browser.cut(nil); return true
            case "v": browser.paste(nil); return true
            case "a": list.selectAllItems(); return true
            case "n" where shift: browser.newFolder(nil); return true
            case "n": WindowManager.shared.newWindow(url: browser.currentURL); return true
            case "t" where shift: WindowManager.shared.reopenClosedTab(nil); return true
            case "t": browser.openTab(browser.currentURL, inBackground: false); return true
            case "w": list.view.window?.performClose(nil); return true
            case "l": browser.focusAddressBar(nil); return true
            case "e", "f": browser.focusSearch(nil); return true
            case "r": browser.refresh(nil); return true
            case "z": browser.undoFileOperation(nil); return true
            case "y": browser.redoFileOperation(nil); return true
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
        case 35 where flags == .option: browser.togglePreviewPane(nil); return true // Alt+P
        case 126 where flags.contains(.option): browser.goUp(nil); return true      // Alt+↑
        case 123 where flags.contains(.option): browser.goBack(nil); return true    // Alt+←
        case 124 where flags.contains(.option): browser.goForward(nil); return true // Alt+→
        case 125 where flags.contains(.command): browser.openSelection(nil); return true // ⌘↓
        default: return false
        }
    }
}
