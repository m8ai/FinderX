import AppKit

/// Kleine, zustandslose Aktionen.
enum Actions {
    static func openInTerminal(_ dir: URL) {
        let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
            ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([dir], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    static func copyPaths(_ urls: [URL]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    /// Öffnet ausdrücklich den Finder (nicht den Standard-Dateibetrachter, der FinderX sein könnte).
    static func revealInFinder(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let script = """
        tell application "Finder"
            reveal (POSIX file "\(first.path.replacingOccurrences(of: "\"", with: "\\\""))" as alias)
            activate
        end tell
        """
        var error: NSDictionary?
        if NSAppleScript(source: script)?.executeAndReturnError(&error) == nil {
            // Ohne Automations-Erlaubnis: Ordner zumindest im Finder öffnen.
            let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
            let dir = first.hasDirectoryPath ? first : first.deletingLastPathComponent()
            NSWorkspace.shared.open([dir], withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    static func share(_ urls: [URL], from view: NSView, rect: NSRect? = nil) {
        guard !urls.isEmpty else { return }
        let picker = NSSharingServicePicker(items: urls)
        picker.show(relativeTo: rect ?? view.bounds, of: view, preferredEdge: .minY)
    }

    /// Eigenschaften-Dialog (Alt+Enter / ⌘I). Ordnergrößen werden im Hintergrund nachgeladen.
    static func showProperties(_ urls: [URL], window: NSWindow?) {
        guard !urls.isEmpty else { return }
        let alert = NSAlert()
        alert.icon = urls.count == 1 ? NSWorkspace.shared.icon(forFile: urls[0].path) : NSImage(named: NSImage.multipleDocumentsName)
        alert.messageText = urls.count == 1 ? Format.displayName(urls[0]) : Format.elements(urls.count)
        alert.addButton(withTitle: "OK")

        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 12)
        label.isSelectable = true
        label.preferredMaxLayoutWidth = 360
        label.frame = NSRect(x: 0, y: 0, width: 360, height: 170)
        alert.accessoryView = label

        let fm = FileManager.default
        var lines: [String] = []
        var needsMeasure = false
        var fileBytes: Int64 = 0
        if urls.count == 1 {
            let url = urls[0]
            let v = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .isDirectoryKey, .isPackageKey,
                                                     .fileSizeKey, .creationDateKey, .contentModificationDateKey,
                                                     .contentAccessDateKey, .isHiddenKey, .isWritableKey])
            lines.append("Typ:\t\t\(v?.localizedTypeDescription ?? "–")")
            lines.append("Ort:\t\t\(url.deletingLastPathComponent().path)")
            if v?.isDirectory == true { needsMeasure = true } else { fileBytes = Int64(v?.fileSize ?? 0) }
            lines.append("Größe:\t\t" + (needsMeasure ? "wird berechnet …" : "\(Format.size(fileBytes)) (\(fileBytes.formatted()) Bytes)"))
            lines.append("")
            lines.append("Erstellt:\t\t\(v?.creationDate.map(Format.date.string) ?? "–")")
            lines.append("Geändert:\t\(v?.contentModificationDate.map(Format.date.string) ?? "–")")
            lines.append("Letzter Zugriff:\t\(v?.contentAccessDate.map(Format.date.string) ?? "–")")
            lines.append("")
            var attrs: [String] = []
            if v?.isHidden == true { attrs.append("Ausgeblendet") }
            if v?.isWritable == false { attrs.append("Schreibgeschützt") }
            lines.append("Attribute:\t\t\(attrs.isEmpty ? "–" : attrs.joined(separator: ", "))")
        } else {
            lines.append("Ort:\t\t\(urls[0].deletingLastPathComponent().path)")
            lines.append("Größe:\t\twird berechnet …")
            needsMeasure = true
        }
        label.stringValue = lines.joined(separator: "\n")

        if needsMeasure {
            let token = CancelToken()
            DispatchQueue.global(qos: .userInitiated).async {
                var size: Int64 = 0, files = 0, folders = 0
                for url in urls {
                    var isDir: ObjCBool = false
                    fm.fileExists(atPath: url.path, isDirectory: &isDir)
                    if isDir.boolValue, let r = FolderSizeCalculator.measure(url, token: token) {
                        size += r.size; files += r.files; folders += r.folders + 1
                    } else {
                        size += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                        files += 1
                    }
                }
                DispatchQueue.main.async {
                    let text = "\(Format.size(size)) (\(size.formatted()) Bytes)\nInhalt:\t\t\(files) Dateien, \(folders) Ordner"
                    label.stringValue = label.stringValue.replacingOccurrences(of: "wird berechnet …", with: text)
                }
            }
            if let window {
                alert.beginSheetModal(for: window) { _ in token.cancel() }
            } else {
                alert.runModal(); token.cancel()
            }
        } else if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

/// Gemeinsame Logik für Drag & Drop: Gleiches Volume = Verschieben, sonst Kopieren; ⌥ erzwingt Kopieren.
enum DropHelper {
    static func urls(from info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    static func operation(for info: NSDraggingInfo, into dir: URL) -> NSDragOperation {
        let sources = urls(from: info)
        guard !sources.isEmpty else { return [] }
        if Trash.isRoot(dir) { // Ablegen im Papierkorb löscht
            return info.draggingSourceOperationMask.contains(.move) && !sources.contains(where: Trash.contains) ? .move : []
        }
        if Trash.contains(dir) { return [] }
        let target = dir.standardizedFileURL.path
        if sources.contains(where: { target == $0.standardizedFileURL.path || target.hasPrefix($0.standardizedFileURL.path + "/") }) {
            return []
        }
        let mask = info.draggingSourceOperationMask
        if NSEvent.modifierFlags.contains(.option) || mask == .copy { return .copy }
        if sources.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL.path == target }) { return [] }
        return sameVolume(sources[0], dir) ? .move : .copy
    }

    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let va = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let vb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let va, let vb else { return true }
        return va.isEqual(vb)
    }
}
