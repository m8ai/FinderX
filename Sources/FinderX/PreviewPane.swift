import AppKit
import Quartz

/// Vorschaufenster rechts (Alt+P), wie im Explorer: Inhalt der markierten Datei plus Eckdaten.
final class PreviewPane: NSView {
    private let preview = QLPreviewView(frame: .zero, style: .normal)!
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(wrappingLabelWithString: "")
    private let infoLabel = NSTextField(wrappingLabelWithString: "")
    private let placeholder = NSTextField(labelWithString: "Wähle eine Datei aus, um eine Vorschau anzuzeigen.")
    private var shownURLs: [URL] = []
    private var pending: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        preview.autostarts = true
        preview.shouldCloseWithWindow = false

        iconView.imageScaling = .scaleProportionallyUpOrDown
        nameLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        nameLabel.alignment = .center
        nameLabel.maximumNumberOfLines = 3
        infoLabel.font = .systemFont(ofSize: 11)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.alignment = .center
        infoLabel.isSelectable = true
        placeholder.textColor = .secondaryLabelColor
        placeholder.font = .systemFont(ofSize: 12)
        placeholder.alignment = .center
        placeholder.lineBreakMode = .byWordWrapping
        placeholder.maximumNumberOfLines = 3

        for v in [preview, iconView, nameLabel, infoLabel, placeholder] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            preview.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            preview.bottomAnchor.constraint(equalTo: nameLabel.topAnchor, constant: -10),

            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 128),
            iconView.heightAnchor.constraint(equalToConstant: 128),

            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            nameLabel.bottomAnchor.constraint(equalTo: infoLabel.topAnchor, constant: -6),
            infoLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            infoLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            infoLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),

            placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholder.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            placeholder.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
        ])
        show([])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Leicht verzögert, damit schnelles Durchblättern mit den Pfeiltasten flüssig bleibt.
    func show(_ items: [FileItem]) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.apply(items) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func apply(_ items: [FileItem]) {
        let urls = items.map(\.url)
        guard urls != shownURLs || items.isEmpty else { return }
        shownURLs = urls
        let empty = items.isEmpty
        placeholder.isHidden = !empty
        nameLabel.isHidden = empty
        infoLabel.isHidden = empty
        guard !empty else {
            preview.isHidden = true
            iconView.isHidden = true
            preview.previewItem = nil
            return
        }
        if items.count > 1 {
            preview.isHidden = true
            preview.previewItem = nil
            iconView.isHidden = false
            iconView.image = NSImage(named: NSImage.multipleDocumentsName)
            nameLabel.stringValue = Format.elements(items.count) + " ausgewählt"
            let sizes = items.compactMap { $0.isDirectory ? $0.folderSize : $0.fileSize }
            infoLabel.stringValue = sizes.count == items.count ? "Gesamt: " + Format.size(sizes.reduce(0, +)) : ""
            return
        }
        let item = items[0]
        nameLabel.stringValue = item.displayName
        var info = [item.typeDescription]
        if let size = item.isDirectory ? item.folderSize : item.fileSize { info.append(Format.size(size)) }
        if let m = item.modified { info.append("Geändert: " + Format.date.string(from: m)) }
        if let c = item.created { info.append("Erstellt: " + Format.date.string(from: c)) }
        infoLabel.stringValue = info.joined(separator: "\n")
        if item.isFolder {
            preview.isHidden = true
            preview.previewItem = nil
            iconView.isHidden = false
            iconView.image = IconCache.shared.icon(for: item.url, size: 128)
        } else {
            iconView.isHidden = true
            preview.isHidden = false
            preview.previewItem = item.url as NSURL
        }
    }

    func clear() {
        pending?.cancel()
        preview.previewItem = nil
        shownURLs = []
    }
}
