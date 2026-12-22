import Foundation

/// Liest aus einer .DS_Store-Datei, wo die Elemente eines Papierkorbs vorher lagen.
/// macOS hat dafür keine Schnittstelle; das Format ist nicht dokumentiert, aber seit Jahren unverändert.
/// Alles wird auf Plausibilität geprüft: Im Zweifel fehlt ein Ort, statt dass etwas abstürzt.
struct DSStore {
    struct Origin: Equatable {
        /// Ordner relativ zum Laufwerk, z. B. "Users/ich/Desktop"
        var folder: String
        /// Name vor dem Löschen; im Papierkorb kann er wegen Namensgleichheit anders lauten.
        var name: String
    }

    /// Ursprünglicher Ort je Dateiname im Papierkorb.
    private(set) var origins: [String: Origin] = [:]

    private let data: [UInt8]
    private var folders: [String: String] = [:]
    private var names: [String: String] = [:]

    init?(contentsOf url: URL) {
        guard let d = try? Data(contentsOf: url) else { return nil }
        self.init(d)
    }

    init?(_ d: Data) {
        data = [UInt8](d)
        guard u32(0) == 1, tag(4) == "Bud1", let infoOffset = u32(8) else { return nil }
        // Verzeichnis der Blöcke. Alle Adressen zählen ab Byte 4.
        let info = infoOffset + 4
        guard let count = u32(info), count <= 65536 else { return nil }
        let blocks = (0..<count).map { u32(info + 8 + $0 * 4) ?? 0 }
        var p = info + 8 + (count + 255) / 256 * 256 * 4
        guard let entries = u32(p), entries <= 16 else { return nil }
        p += 4
        var root: Int?
        for _ in 0..<entries {
            guard p < data.count else { return nil }
            let length = Int(data[p])
            if length == 4, tag(p + 1) == "DSDB" { root = u32(p + 1 + length) }
            p += 1 + length + 4
        }
        func offset(_ block: Int) -> Int? {
            guard block < blocks.count, blocks[block] != 0 else { return nil }
            return (blocks[block] & ~0x1f) + 4
        }
        guard let root, let header = offset(root), let first = u32(header) else { return nil }

        var visited: Set<Int> = []
        var queue = [first]
        while let block = queue.popLast() {
            guard visited.insert(block).inserted, var p = offset(block),
                  let last = u32(p), let count = u32(p + 4), count <= data.count else { continue }
            p += 8
            if last != 0 { queue.append(last) }
            for _ in 0..<count {
                if last != 0 {
                    guard let child = u32(p) else { break }
                    queue.append(child)
                    p += 4
                }
                guard let next = readRecord(at: p) else { break }
                p = next
            }
        }
        for (file, folder) in folders {
            origins[file] = Origin(folder: folder.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                                   name: names[file] ?? file)
        }
    }

    /// Liest einen Eintrag und liefert die Stelle danach; `nil` bei unbekanntem Aufbau.
    private mutating func readRecord(at start: Int) -> Int? {
        guard let (file, p) = string(start), let kind = tag(p), let type = tag(p + 4) else { return nil }
        let value = p + 8
        switch type {
        case "bool": return value + 1
        case "long", "shor", "type": return value + 4
        case "comp", "dutc": return value + 8
        case "blob":
            guard let n = u32(value) else { return nil }
            return value + 4 + n
        case "ustr":
            guard let (text, end) = string(value) else { return nil }
            if kind == "ptbL" { folders[file] = text }
            if kind == "ptbN" { names[file] = text }
            return end
        default: return nil
        }
    }

    private func u32(_ p: Int) -> Int? {
        guard p >= 0, p + 4 <= data.count else { return nil }
        return data[p..<p + 4].reduce(0) { $0 << 8 | Int($1) }
    }

    private func tag(_ p: Int) -> String? {
        guard p >= 0, p + 4 <= data.count else { return nil }
        return String(bytes: data[p..<p + 4], encoding: .isoLatin1)
    }

    /// Länge (in UTF-16-Zeichen) und Text; dazu die Stelle danach.
    private func string(_ p: Int) -> (String, Int)? {
        guard let n = u32(p), n <= 4096, p + 4 + n * 2 <= data.count else { return nil }
        let units = (0..<n).map { UInt16(data[p + 4 + $0 * 2]) << 8 | UInt16(data[p + 5 + $0 * 2]) }
        return (String(decoding: units, as: UTF16.self), p + 4 + n * 2)
    }
}
