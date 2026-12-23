import KartingCore
import Foundation

struct ArchivePilotIndex: Codable {
    struct Entry: Identifiable, Codable {
        var pilot: Pilot
        var names: Set<String>
        var lastSeen: Date?

        var id: TimingProfileReference { pilot.reference }
    }

    private(set) var indexedHeatIDs: Set<Int> = []
    private var entries: [TimingProfileReference: Entry] = [:]
    var nextCursor: Int?
    var hasScannedLatest = false

    mutating func record(_ pilots: [Pilot], in heat: HeatSummary) {
        guard indexedHeatIDs.insert(heat.id).inserted else { return }
        let date = ArchiveTime.date("\(heat.date) \(heat.time)", format: "dd.MM.yyyy HH:mm")
        merge(pilots, seenAt: date)
    }

    mutating func seed(_ pilots: [Pilot]) {
        merge(pilots, seenAt: nil)
    }

    private mutating func merge(_ pilots: [Pilot], seenAt date: Date?) {
        for pilot in pilots {
            let names = Set([pilot.name, pilot.nickname].compactMap { $0 })
            if var entry = entries[pilot.reference] {
                entry.names.formUnion(names)
                if let date, (entry.lastSeen ?? .distantPast) < date {
                    entry.pilot = pilot
                    entry.lastSeen = date
                }
                entries[pilot.reference] = entry
            } else {
                entries[pilot.reference] = Entry(pilot: pilot, names: names, lastSeen: date)
            }
        }
    }

    func matches(_ text: String) -> [Entry] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return entries.values.filter { entry in
            String(entry.id.id) == query || entry.names.contains { $0.localizedStandardContains(query) }
        }.sorted { first, second in
            let order = first.pilot.displayName.localizedStandardCompare(second.pilot.displayName)
            return order == .orderedSame ? first.id.id < second.id.id : order == .orderedAscending
        }
    }
}
