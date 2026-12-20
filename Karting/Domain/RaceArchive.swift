import Foundation

struct RaceDay: Identifiable, Sendable {
    let id: String
    var heats: [HeatSummary] = []
}

struct HeatSummary: Identifiable, Sendable {
    let id: Int
    let name: String
    let date: String
    let time: String
    let driverCount: Int?
    var configuration: String?
    var source: DataSource = .publicArchive
}

struct ArchivePage: Sendable {
    let days: [RaceDay]
    var nextCursor: Int?
}

enum RaceTrack: String, CaseIterable, Codable, Sendable {
    case drive
    case narvskaya
    case premium
    case pulkovo
    case revo
    case primo

    var name: String {
        switch self {
        case .drive: String(localized: "Драйв")
        case .narvskaya: String(localized: "Нарвская")
        case .premium: String(localized: "Премиум")
        case .pulkovo: String(localized: "Пулково")
        case .revo: String(localized: "Рево")
        case .primo: String(localized: "Примо")
        }
    }

    var clubName: String {
        switch self {
        case .drive: String(localized: "Пит-Стоп Драйв")
        case .narvskaya: String(localized: "Пит-Стоп Нарвская")
        case .premium: String(localized: "Пит-Стоп Премиум")
        case .pulkovo: String(localized: "Пит-Стоп Пулково")
        case .revo: String(localized: "Пит-Стоп Рево")
        case .primo: "Primo Karting"
        }
    }

    var usesActivityBox: Bool {
        switch self {
        case .narvskaya, .premium, .pulkovo, .revo: true
        case .drive, .primo: false
        }
    }
}

protocol RaceArchive: Sendable {
    func history(track: RaceTrack, before cursor: Int?) async throws -> ArchivePage
    func publicHistory(track: RaceTrack, before cursor: Int?) async throws -> ArchivePage
    func results(track: RaceTrack, heat: HeatSummary) async throws -> HeatDetails
    func startTime(track: RaceTrack, heatID: Int) async throws -> Date?
    func pilotSearchPage(track: RaceTrack, before cursor: Int?) async throws -> (ArchivePage, [Pilot])
    func protocolPilots(track: RaceTrack, heatID: Int) async throws -> [Pilot]
}

extension RaceArchive {
    func heats(on track: RaceTrack, near start: Date) async throws -> [HeatSummary] {
        let lookahead = track == .drive ? 120 : 3600
        let page = try await publicHistory(track: track, before: Int(start.timeIntervalSince1970) + lookahead)
        var seen: Set<Int> = []
        return page.days.flatMap(\.heats).filter { heat in
            guard let date = ArchiveTime.date("\(heat.date) \(heat.time)", format: "dd.MM.yyyy HH:mm") else { return false }
            return abs(date.timeIntervalSince(start)) < 60 && seen.insert(heat.id).inserted
        }
    }

    func heat(matching record: ActivityBoxPilotRanking, for pilot: Pilot) async throws -> HeatSummary? {
        guard let timestamp = record.recordedAt, (record.date?.count ?? 0) > 10, let best = record.lapTime,
              let kart = ActivityBoxKartRecord.kartNumber(record.kart), let alias = record.participant else { return nil }
        let track = pilot.reference.track
        let page = try await publicHistory(track: track, before: Int(timestamp.timeIntervalSince1970) + 7200)
        let candidates = page.days.flatMap(\.heats).filter { heat in
            guard let start = ArchiveTime.date("\(heat.date) \(heat.time)", format: "dd.MM.yyyy HH:mm") else { return false }
            return ActivityBoxRankingTime.matches(recordedAt: timestamp, startedAt: start)
        }
        guard candidates.count <= 8 else { return nil }
        var matchedHeat: HeatSummary?
        for heat in candidates {
            try Task.checkCancellation()
            let details = try await results(track: track, heat: heat)
            let matches = details.matchingRankingDrivers(alias: alias, kart: kart, best: best)
            if matches.isEmpty { continue }
            guard matches.count == 1, matches.first?.profile == pilot.reference else { return nil }
            if matchedHeat == nil { matchedHeat = heat }
        }
        return matchedHeat
    }

    func pilots(on track: RaceTrack, startedAt start: Date, matching finishes: [Int: PilotRaceMatch.Finish]) async throws -> [Int: Pilot] {
        try await matchedDrivers(on: track, startedAt: start, matching: finishes).compactMapValues { result in
            result.profile.map { Pilot(reference: $0, name: result.name, nickname: result.nickname) }
        }
    }

    func matchedDrivers(on track: RaceTrack, startedAt start: Date,
                        matching finishes: [Int: PilotRaceMatch.Finish]) async throws -> [Int: DriverResult] {
        guard !finishes.isEmpty else { return [:] }
        let heats = try await heats(on: track, near: start)
        guard heats.count <= 4 else { return [:] }
        var found: [Int: DriverResult] = [:]
        var ambiguous: Set<Int> = []
        for heat in heats {
            try Task.checkCancellation()
            let details = try await results(track: track, heat: heat)
            if let publishedStart = details.startedAt, abs(publishedStart.timeIntervalSince(start)) >= 60 { continue }
            for (id, finish) in finishes where !ambiguous.contains(id) {
                let matches = details.drivers.filter { finish.matches($0) || finish.matchesLaps($0) }
                guard !matches.isEmpty else { continue }
                guard found[id] == nil, matches.count == 1, let result = matches.first, let reference = result.profile,
                      reference.track == track, reference.kind == .driver else {
                    found[id] = nil
                    ambiguous.insert(id)
                    continue
                }
                found[id] = result
            }
        }
        let counts = Dictionary(grouping: found.values.compactMap(\.profile), by: { $0 })
        return found.filter { _, driver in
            guard let reference = driver.profile else { return false }
            return counts[reference]?.count == 1
        }
    }
}

struct ArchiveRacePilotLookup: Hashable, Sendable {
    let track: RaceTrack
    let startedAt: Date
    let finish: PilotRaceMatch.Finish

    func pilot(in archive: any RaceArchive) async throws -> Pilot? {
        try await archive.pilots(on: track, startedAt: startedAt, matching: [0: finish])[0]
    }
}

enum ArchiveError: LocalizedError {
    case server
    case format

    var errorDescription: String? {
        switch self {
        case .server: String(localized: "Архив заездов временно недоступен.")
        case .format: String(localized: "Не удалось прочитать данные архива.")
        }
    }
}

extension HeatDetails {
    func matchingRankingDrivers(alias: String, kart: String, best: Int) -> [DriverResult] {
        drivers.filter { driver in
            ArchiveTime.milliseconds(driver.bestLap) == best && ActivityBoxKartRecord.kartNumber(driver.kartForBestLap) == kart
                && [driver.name, driver.nickname].compactMap { $0 }.contains {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(alias) == .orderedSame
                }
        }
    }

    func confirms(_ record: ActivityBoxPilotRanking, for pilot: Pilot) -> Bool {
        guard let start = startedAt, let stamp = record.recordedAt, (-3600...1800).contains(stamp.timeIntervalSince(start)),
              let alias = record.participant, let best = record.lapTime,
              let kart = ActivityBoxKartRecord.kartNumber(record.kart) else { return false }
        let matches = matchingRankingDrivers(alias: alias, kart: kart, best: best)
        return matches.count == 1 && matches.first?.profile == pilot.reference
    }
}
