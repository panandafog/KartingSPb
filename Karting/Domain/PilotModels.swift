import Foundation

struct TimingProfileReference: Hashable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case driver = "drivers"
        case kart = "karts"
    }

    let track: RaceTrack
    let kind: Kind
    let id: Int

    init?(track: RaceTrack, kind: Kind, id: Int) {
        guard id > 0 else { return nil }
        self.track = track
        self.kind = kind
        self.id = id
    }
}

struct Pilot: Identifiable, Equatable, Codable, Sendable {
    let reference: TimingProfileReference
    var name: String?
    var nickname: String?

    var id: TimingProfileReference { reference }
    var displayName: String { name ?? String(localized: "Пилот №\(reference.id)") }
}

struct PilotRanking: Identifiable, Sendable {
    let pilot: Pilot
    let bestLap: Int

    var id: TimingProfileReference { pilot.id }
}

enum TimingPeriod: String, CaseIterable, Identifiable, Sendable {
    case day = "1d"
    case week = "7d"
    case fortnight = "14d"

    var id: Self { self }
    var title: String {
        switch self {
        case .day: String(localized: "1 день")
        case .week: String(localized: "7 дней")
        case .fortnight: String(localized: "14 дней")
        }
    }

    var days: Int {
        switch self {
        case .day: 1
        case .week: 7
        case .fortnight: 14
        }
    }
}

struct TimingRankingScope: Hashable, Sendable {
    let track: RaceTrack
    let period: TimingPeriod
}

struct KartRanking: Identifiable, Sendable {
    let id: TimingProfileReference
    let bestLap: Int
    var sample: KartLapSample?
}

struct KartLapSample: Sendable {
    let results: [TimingProfileResult]
    let driverResults: [TimingProfileResult]
    let heatCount: Int
    let averageLap: Int?

    init(results: [TimingProfileResult]) {
        driverResults = results.filter { $0.counterpart?.kind == .driver && $0.lapTime > 0 }
        let bestByHeat = Dictionary(results.map { ($0.heat.id, $0) }, uniquingKeysWith: { $0.lapTime <= $1.lapTime ? $0 : $1 })
        self.results = bestByHeat.values.sorted { $0.heat.id < $1.heat.id }
        heatCount = bestByHeat.count
        let total = bestByHeat.values.reduce(0.0) { $0 + Double($1.lapTime) }
        averageLap = bestByHeat.isEmpty ? nil : Int(exactly: (total / Double(heatCount)).rounded())
    }
}

struct TimingProfile: Sendable {
    let name: String
    let lapCount: Int?
    let heatCount: Int?
    let results: [TimingProfileResult]
    var activityDays: [Date] = []

    var bestLap: Int? { results.map(\.lapTime).min() }
}

struct TimingProfileResult: Identifiable, Sendable {
    let id: Int
    let heat: HeatSummary
    let lapTime: Int
    let date: Date?
    let when: String
    let counterpart: TimingProfileReference?
    let counterpartName: String?

    var displayDateAndTime: String {
        guard let date else { return when }
        return [date.formatted(ArchiveTime.displayDate), date.formatted(ArchiveTime.displayClock)].joined(separator: " · ")
    }
}

enum PilotRaceMatch {
    struct Finish: Hashable, Sendable {
        let name: String
        let position: Int
        let bestLap: Int
        var kart: String?
        private var sequence: [Int] = []

        init?(name: String, position: Int?, bestLap: Int?, kart: String? = nil) {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !["Без имени", "-", "—"].contains(name), let position, position > 0, let bestLap, bestLap > 0 else {
                return nil
            }
            self.name = name
            self.position = position
            self.bestLap = bestLap
            self.kart = kart
        }

        init?(_ result: DriverResult) {
            self.init(name: result.name, position: result.position.flatMap(Int.init),
                      bestLap: ArchiveTime.milliseconds(result.bestLap), kart: result.kartForBestLap)
            sequence = Self.lapSequence(result.lapResults)
        }

        private static func lapSequence(_ laps: [LapResult]) -> [Int] {
            var sequence: [Int] = []
            var previous: Int?
            for lap in laps {
                if let previous, let number = lap.number, number <= previous || previous + 1 != number {
                    sequence.append(0)
                }
                previous = lap.number
                sequence.append(lap.countsForRace ? max(0, lap.time ?? 0) : 0)
            }
            return sequence
        }

        // Match consecutive timed laps even when the feeds disagree about the out lap.
        func matchesLaps(_ result: DriverResult) -> Bool {
            guard sequence.count >= 4, result.lapResults.count >= 4,
                  ArchiveTime.milliseconds(result.bestLap) == bestLap else { return false }
            if let kart = ActivityBoxKartRecord.kartNumber(kart),
               let other = ActivityBoxKartRecord.kartNumber(result.kartForBestLap), kart != other { return false }
            return matchesSequence(result.lapResults)
        }

        func matchesSequence(_ laps: [LapResult]) -> Bool {
            guard sequence.count >= 4, laps.count >= 4 else { return false }
            let other = Self.lapSequence(laps)
            let starts = Dictionary(grouping: other.indices, by: { other[$0] })
            for index in 0...(sequence.count - 4) {
                let laps = sequence[index..<(index + 4)]
                guard !laps.contains(0), Set(laps).count == 4 else { continue }
                for start in starts[sequence[index]] ?? [] where start + 4 <= other.count {
                    if laps.elementsEqual(other[start..<(start + 4)]) { return true }
                }
            }
            return false
        }

        func matches(_ result: DriverResult) -> Bool {
            guard result.position.flatMap(Int.init) == position, ArchiveTime.milliseconds(result.bestLap) == bestLap else { return false }
            if let kart = kart.flatMap(Int.init), let otherKart = result.kartForBestLap.flatMap(Int.init), kart != otherKart { return false }
            return [result.name, result.nickname].compactMap { $0 }.contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame
            }
        }
    }

    static func winner(in details: HeatDetails, named name: String) -> DriverResult? {
        let winners = details.drivers.filter { $0.position == "1" }
        guard winners.count == 1, let winner = winners.first else { return nil }
        let names = [winner.name, winner.nickname].compactMap { $0 }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return names.contains { $0.caseInsensitiveCompare(name) == .orderedSame } ? winner : nil
    }

    static func confirmsIdentity(personal: [ActivityBoxRaceSummary], archive: [TimingProfileResult]) -> Bool {
        let laps = Dictionary(grouping: archive, by: \.lapTime)
        let personalRaces = Dictionary(personal.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values
        let candidates = personalRaces.compactMap { race -> Int? in
            guard let start = race.startedAt, let best = race.personalBestLap, best > 0 else { return nil }
            let heatIDs = Set((laps[best] ?? []).compactMap { result -> Int? in
                guard let date = result.date, abs(date.timeIntervalSince(start)) < 60 else { return nil }
                return result.heat.id
            })
            return heatIDs.count == 1 ? heatIDs.first : nil
        }
        let matchesByHeat = Dictionary(grouping: candidates, by: { $0 })
        return matchesByHeat.values.count { $0.count == 1 } >= 2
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
