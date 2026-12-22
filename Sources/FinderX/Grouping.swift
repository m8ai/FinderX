import AppKit

/// Gruppen in der Dateiliste, mit den Bezeichnungen des Explorers.
enum Grouping: String, CaseIterable {
    case none, type, modified, size

    var title: String {
        switch self {
        case .none: "(Keine)"
        case .type: "Typ"
        case .modified: "Änderungsdatum"
        case .size: "Größe"
        }
    }

    /// Spalte, deren Sortierrichtung auch die Reihenfolge der Gruppen bestimmt.
    private var column: FileColumn? {
        switch self {
        case .none: nil
        case .type: .type
        case .modified: .modified
        case .size: .size
        }
    }

    private static let folders = "Ordner"
    private static let dates = ["Heute", "Gestern", "Anfang dieser Woche", "Letzte Woche", "Anfang dieses Monats",
                                "Letzter Monat", "Anfang dieses Jahres", "Vor langer Zeit", "Ohne Datum"]
    private static let sizes: [(limit: Int64, title: String)] = [
        (0, "Leer (0 KB)"), (16_000, "Winzig (0 – 16 KB)"), (1_000_000, "Klein (16 KB – 1 MB)"),
        (128_000_000, "Mittel (1 – 128 MB)"), (1_000_000_000, "Groß (128 MB – 1 GB)"),
        (4_000_000_000, "Riesig (1 – 4 GB)"), (.max, "Gigantisch (> 4 GB)"),
    ]
    private static let unknownSize = "Größe unbekannt" // Pakete, deren Größe noch berechnet wird

    /// Teilt sortierte Einträge in Gruppen; die Reihenfolge innerhalb einer Gruppe bleibt.
    func split(_ items: [FileItem], sortKey: FileColumn, ascending: Bool, now: Date = Date(),
               calendar: Calendar = .current) -> [(title: String, items: [FileItem])] {
        guard self != .none else { return [] }
        var groups: [String: [FileItem]] = [:]
        let days = self == .modified ? DayLimits(now: now, calendar: calendar) : nil
        for item in items {
            let title: String
            switch self {
            case .modified: title = Self.dates[days!.index(of: item.modified)]
            case _ where item.isFolder: title = Self.folders
            case .size:
                let size = item.sizeForSorting
                title = size < 0 ? Self.unknownSize : Self.sizes.first { size <= $0.limit }!.title
            default: title = item.typeDescription
            }
            groups[title, default: []].append(item)
        }
        var order: [String]
        switch self {
        case .modified: order = Self.dates                              // Neues zuerst
        case .size: order = Self.sizes.map(\.title).reversed() + [Self.unknownSize] // Großes zuerst
        default: order = groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        if sortKey == column, ascending != (self == .type) { order.reverse() }
        if self != .modified { order = [Self.folders] + order.filter { $0 != Self.folders } }
        return order.compactMap { title in groups[title].map { (title, $0) } }
    }

    /// Grenzen der Zeiträume, einmal berechnet statt für jede Datei.
    private struct DayLimits {
        private let limits: [Date]

        init(now: Date, calendar: Calendar) {
            let today = calendar.startOfDay(for: now)
            let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today
            let month = calendar.dateInterval(of: .month, for: now)?.start ?? today
            let year = calendar.dateInterval(of: .year, for: now)?.start ?? today
            func before(_ date: Date, _ unit: Calendar.Component) -> Date {
                calendar.date(byAdding: unit, value: -1, to: date) ?? date
            }
            limits = [today, before(today, .day), week, before(week, .weekOfYear), month, before(month, .month), year]
        }

        func index(of date: Date?) -> Int {
            guard let date else { return Grouping.dates.count - 1 }
            return limits.firstIndex { date >= $0 } ?? limits.count
        }
    }
}

/// Eine Gruppe in der Liste: Überschrift und die Stellen ihrer Einträge.
struct ItemGroup: Equatable {
    let title: String
    let range: Range<Int>
    var label: String { "\(title) (\(range.count))" }
}

/// Überschrift in den Symbol- und Kachelansichten. Ein Klick markiert die ganze Gruppe (wie im Explorer).
final class GroupHeaderView: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("GroupHeader")
    let label = GroupHeaderView.makeLabel()
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) { onClick?() }

    static func makeLabel() -> NSTextField {
        let t = NSTextField(labelWithString: "")
        t.font = .systemFont(ofSize: 12, weight: .semibold)
        t.textColor = .controlAccentColor
        t.lineBreakMode = .byTruncatingTail
        t.translatesAutoresizingMaskIntoConstraints = false
        return t
    }
}
