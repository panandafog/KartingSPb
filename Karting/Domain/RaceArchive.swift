import KartingCore
import Foundation

extension RaceTrack {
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
        let search = PilotHeatSearch(track: track, start: start)
        let page = try await publicHistory(track: track, before: search.cursor)
        return search.candidates(in: page.days.flatMap(\.heats)).map(\.heat)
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

    func matchedDrivers(on track: RaceTrack, startedAt start: Date, name: String? = nil,
                        matching finishes: [Int: PilotRaceMatch.Finish]) async throws -> [Int: DriverResult] {
        guard !finishes.isEmpty else { return [:] }
        let search = PilotHeatSearch(track: track, start: start, name: name, hasLapSequence: finishes.values.contains(where: \.hasLapSequence))
        let page = try await publicHistory(track: track, before: search.cursor)
        let candidates = search.candidates(in: page.days.flatMap(\.heats))
        var rosters: [[DriverResult]] = []
        var aligned = Set<Int>()
        for candidate in candidates {
            try Task.checkCancellation()
            let details = try await results(track: track, heat: candidate.heat)
            if details.startedAt.map({ abs($0.timeIntervalSince(start)) < 60 }) ?? candidate.aligned {
                aligned.insert(rosters.count)
            }
            rosters.append(details.drivers)
        }
        return PilotRaceMatch.resolve(finishes, in: rosters, on: track, alignedStarts: aligned)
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
