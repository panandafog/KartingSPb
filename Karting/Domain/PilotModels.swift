import KartingCore
import Foundation

extension Pilot {
    var displayName: String { name ?? String(localized: "Пилот №\(reference.id)") }
}

extension TimingPeriod {
    var title: String {
        switch self {
        case .day: String(localized: "1 день")
        case .week: String(localized: "7 дней")
        case .fortnight: String(localized: "14 дней")
        }
    }
}

extension TimingProfileResult {
    var displayDateAndTime: String {
        guard let date else { return when }
        return [date.formatted(ArchiveTime.displayDate), date.formatted(ArchiveTime.displayClock)].joined(separator: " · ")
    }
}

protocol PilotCatalog: Sendable {
    func recentPilots(for track: RaceTrack) async throws -> [Pilot]
    func pilotRankings(for scope: TimingRankingScope) async throws -> [PilotRanking]
    func kartRankings(for scope: TimingRankingScope) async throws -> [KartRanking]
    func profile(_ reference: TimingProfileReference, period: TimingPeriod) async throws -> TimingProfile
    func listedHeats(for drivers: Set<TimingProfileReference>, on day: Date) async throws -> [TimingProfileReference: [HeatSummary]]
    func profileURL(_ reference: TimingProfileReference, period: TimingPeriod) -> URL?
}

extension PilotCatalog {
    func listedHeats(for reference: TimingProfileReference, on day: Date) async throws -> [HeatSummary] {
        try await listedHeats(for: [reference], on: day)[reference] ?? []
    }
}

struct PublicRecordGroup: Identifiable, Sendable {
    struct Record: Identifiable, Sendable {
        let rank: Int
        let name: String
        let lapTime: Int
        var id: Int { rank }
    }

    let id: String
    let title: String
    let subtitle: String?
    let source: DataSource
    let records: [Record]
}

struct PrimoPublicResults: Sendable {
    struct Roster: Identifiable, Sendable {
        let heat: HeatSummary
        let names: [String]
        var id: Int { heat.id }
    }

    let records: [PublicRecordGroup]
    let recentRosters: [Roster]
}

/// A driver's results, scoped to one venue. Activity Box summaries describe the signed-in
/// user's laps, so only archive rows belonging to this driver supply times for the chart.
struct PilotHistory {
    struct Entry: Identifiable {
        let id: String
        let date: Date?
        let heat: HeatSummary?
        var bestLap: Int?
        var kart: TimingProfileReference?
        var race: ActivityBoxRaceSummary?
        var victory = false

        var point: LapTrendPoint? {
            guard let date, let heat, let bestLap, bestLap > 0 else { return nil }
            return LapTrendPoint(id: id, title: heat.name, date: date, milliseconds: bestLap)
        }
    }

    private(set) var archive: [Int: Entry] = [:]
    private(set) var pendingDays: [Date] = []
    private(set) var pendingHeats: [Int: HeatSummary] = [:]
    var hasMore: Bool { !pendingDays.isEmpty || !pendingHeats.isEmpty }

    init(profile: TimingProfile? = nil) {
        guard let profile else { return }
        for row in profile.results {
            let id = row.heat.id
            if let best = archive[id]?.bestLap, best <= row.lapTime { continue }
            archive[id] = Entry(id: "heat-\(id)", date: row.date, heat: row.heat, bestLap: row.lapTime, kart: row.counterpart)
        }
        // A day in the initial table can still contain other heats.
        pendingDays = Set(profile.activityDays).sorted(by: >)
    }

    mutating func add(_ heats: [HeatSummary], on day: Date) {
        pendingDays.removeAll { $0 == day }
        for heat in heats where archive[heat.id] == nil {
            let date = ArchiveTime.date("\(heat.date) \(heat.time)", format: "dd.MM.yyyy HH:mm")
            archive[heat.id] = Entry(id: "heat-\(heat.id)", date: date, heat: heat)
            pendingHeats[heat.id] = heat
        }
    }

    mutating func apply(_ details: HeatDetails, heatID: Int, driver: TimingProfileReference) {
        guard driver.kind == .driver, let heat = pendingHeats.removeValue(forKey: heatID) else { return }
        let matches = details.drivers.filter { $0.profile == driver }
        guard matches.count == 1, let result = matches.first else { return }
        let kart = result.kartProfile.flatMap { $0.track == driver.track && $0.kind == .kart ? $0 : nil }
            ?? result.kartForBestLap.flatMap(Int.init).flatMap { TimingProfileReference(track: driver.track, kind: .kart, id: $0) }
        archive[heatID] = Entry(id: "heat-\(heatID)", date: details.startedAt ?? archive[heatID]?.date,
                                heat: heat, bestLap: ArchiveTime.milliseconds(result.bestLap), kart: kart)
    }

    func entries(victories: [ActivityBoxRaceSummary], appearances: [ActivityBoxRaceSummary]) -> [Entry] {
        var combined = archive
        var extra: [Entry] = []
        var seen = Set<String>()
        let wins = Set(victories.map(\.id))
        let races = (victories + appearances).filter { seen.insert($0.id).inserted }
        // Public start times have minute precision. Only merge one-to-one matches.
        func minute(_ date: Date) -> Int { Int(floor(date.timeIntervalSince1970 / 60)) }
        var slots: [Int: [Int]] = [:]
        for (id, entry) in archive {
            if let date = entry.date { slots[minute(date), default: []].append(id) }
        }
        let timedRaces = races.filter { ($0.date?.count ?? 0) > 10 }
        let raceSlots = Dictionary(grouping: timedRaces.compactMap(\.startedAt), by: minute)
        for race in races {
            let victory = wins.contains(race.id)
            if (race.date?.count ?? 0) > 10, let date = race.startedAt, let ids = slots[minute(date)], ids.count == 1,
               let id = ids.first, raceSlots[minute(date)]?.count == 1 {
                combined[id]?.race = race
                combined[id]?.victory = victory
            } else {
                extra.append(Entry(id: "box-\(race.id)", date: race.startedAt, heat: nil, race: race, victory: victory))
            }
        }
        return (Array(combined.values) + extra).sorted {
            ($0.date ?? .distantPast, $0.id) > ($1.date ?? .distantPast, $1.id)
        }
    }
}
