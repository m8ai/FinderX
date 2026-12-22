import AppKit
import QuickLookThumbnailing

/// Vergleich zweier gleichnamiger Elemente: Was ist neuer, was ist größer?
struct ConflictComparison {
    enum Side { case existing, new }
    /// Neueres bzw. größeres Element; `nil`, wenn gleich oder unbekannt.
    let newer: Side?
    let larger: Side?
    let sameDate: Bool
    let sameSize: Bool

    init(existingDate: Date?, existingSize: Int64?, newDate: Date?, newSize: Int64?) {
        if let a = existingDate, let b = newDate {
            // USB-Sticks speichern Zeiten nur auf zwei Sekunden genau.
            sameDate = abs(a.timeIntervalSince(b)) <= 2
            newer = sameDate ? nil : (a > b ? .existing : .new)
        } else {
            sameDate = false
            newer = nil
        }
        sameSize = existingSize != nil && existingSize == newSize
        if let a = existingSize, let b = newSize, a != b { larger = a > b ? .existing : .new } else { larger = nil }
    }

    func dateNote(_ side: Side) -> String { newer == side ? "neuer" : "" }
    func sizeNote(_ side: Side) -> String { larger == side ? "größer" : "" }

    /// Zusammenfassung für den Dialog.
    var summary: String? {
        if sameDate && sameSize { return "Beide sind gleich groß und gleich alt, vermutlich dieselbe Version." }
        switch newer {
        case .existing: return "Achtung: Das vorhandene Element ist neuer."
        case .new: return "Das neue Element ist neuer."
        case nil: return nil
        }
    }
}

/// Zeigt beide Elemente nebeneinander mit Vorschau, Größe und Änderungsdatum.
final class ConflictView: NSStackView {
    private final class Card: NSStackView {
        let picture = NSImageView()
        let date = NSTextField(labelWithString: "")
        let size = NSTextField(labelWithString: "")

        init(heading: String, url: URL) {
            super.init(frame: .zero)
            orientation = .vertical
            alignment = .centerX
            spacing = 4
            let title = NSTextField(labelWithString: heading)
            title.font = .systemFont(ofSize: 12, weight: .semibold)
            let place = NSTextField(labelWithString: "in „\(Format.displayName(url.deletingLastPathComponent()))“")
            place.toolTip = url.path
            place.textColor = .secondaryLabelColor
            for l in [place, date, size] {
                l.font = .systemFont(ofSize: 11)
                l.lineBreakMode = .byTruncatingMiddle
                l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            picture.imageScaling = .scaleProportionallyUpOrDown
            picture.setAccessibilityLabel("Vorschau")
            for v in [title, picture, place, date, size] as [NSView] { addArrangedSubview(v) }
            NSLayoutConstraint.activate([
                picture.widthAnchor.constraint(equalToConstant: 96),
                picture.heightAnchor.constraint(equalToConstant: 96),
                widthAnchor.constraint(equalToConstant: 200),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        func set(_ label: NSTextField, _ text: String, note: String) {
            let s = NSMutableAttributedString(string: text, attributes: [.foregroundColor: NSColor.labelColor,
                                                                        .font: NSFont.systemFont(ofSize: 11)])
            if !note.isEmpty {
                s.append(NSAttributedString(string: "  \(note)", attributes: [
                    .foregroundColor: NSColor.controlAccentColor, .font: NSFont.systemFont(ofSize: 11, weight: .bold)]))
            }
            label.attributedStringValue = s
        }
    }

    private let existing: FileItem
    private let new: FileItem
    private let cards: (existing: Card, new: Card)
    private let token = CancelToken()
    /// Meldet den Vergleich, auch erneut, sobald Ordnergrößen berechnet sind.
    var onChange: ((ConflictComparison) -> Void)? { didSet { update() } }

    init(existing: URL, new: URL) {
        self.existing = FileItem(url: existing)
        self.new = FileItem(url: new)
        cards = (Card(heading: "Bereits vorhanden", url: existing), Card(heading: "Neu", url: new))
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .top
        spacing = 16
        addArrangedSubview(cards.existing)
        addArrangedSubview(cards.new)
        update()
        for (item, card) in [(self.existing, cards.existing), (self.new, cards.new)] {
            card.picture.image = ThumbnailCache.shared.image(for: item, size: 96, scale: 2) { card.picture.image = $0 }
            if item.isDirectory { measure(item) }
        }
        frame.size = fittingSize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { token.cancel() }

    private func measure(_ item: FileItem) {
        let url = item.url, token = token
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let result = FolderSizeCalculator.measure(url, token: token) else { return }
            DispatchQueue.main.async {
                item.folderSize = result.size
                self?.update()
            }
        }
    }

    private static func size(_ item: FileItem) -> Int64? { item.isDirectory ? item.folderSize : item.fileSize }

    private func update() {
        let c = ConflictComparison(existingDate: existing.modified, existingSize: Self.size(existing),
                                   newDate: new.modified, newSize: Self.size(new))
        for (item, card, side) in [(existing, cards.existing, ConflictComparison.Side.existing), (new, cards.new, .new)] {
            card.set(card.date, item.modified.map(Format.date.string) ?? "Datum unbekannt", note: c.dateNote(side))
            card.set(card.size, Self.size(item).map(Format.size) ?? (item.isDirectory ? "Größe wird berechnet …" : "–"),
                     note: c.sizeNote(side))
        }
        onChange?(c)
    }

    /// Texte beider Karten, für Tests.
    var texts: [String] { [cards.existing, cards.new].flatMap { [$0.date.stringValue, $0.size.stringValue] } }

    // MARK: Dialog

    static func ask(new: URL, existing: URL) -> (FileOps.Conflict, Bool) {
        let alert = NSAlert()
        let view = ConflictView(existing: existing, new: new)
        alert.messageText = "„\(new.lastPathComponent)“ ist im Zielordner bereits vorhanden."
        let consequence = view.existing.isFolder
            ? "Beim Ersetzen wird der vorhandene Ordner nicht zusammengeführt, sondern kommt ganz in den Papierkorb."
            : "Beim Ersetzen kommt das vorhandene Element in den Papierkorb."
        view.onChange = { [weak alert] c in
            alert?.informativeText = [c.summary, consequence].compactMap { $0 }.joined(separator: "\n")
        }
        alert.accessoryView = view
        alert.addButton(withTitle: "Ersetzen")
        alert.addButton(withTitle: "Beide behalten")
        alert.addButton(withTitle: "Überspringen").keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Für alle weiteren Konflikte übernehmen"
        let response = alert.runModal()
        let forAll = alert.suppressionButton?.state == .on
        switch response {
        case .alertFirstButtonReturn: return (.replace, forAll)
        case .alertSecondButtonReturn: return (.keepBoth, forAll)
        default: return (.skip, forAll)
        }
    }
}
