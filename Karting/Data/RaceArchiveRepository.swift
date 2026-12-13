import Foundation

struct RaceArchiveRepository: RaceArchive {
    private let kartChrono: KartChronoArchive
    private let timing: TimingArchive
    private let primo: PrimoArchive

    init(http: any HTTPTransport) {
        kartChrono = KartChronoArchive(http: http)
        timing = TimingArchive(http: http)
        primo = PrimoArchive(http: http)
    }

    func history(track: RaceTrack, before cursor: Int?) async throws -> ArchivePage {
        switch track {
        case .drive: ArchivePage(days: try await kartChrono.history())
        case .narvskaya, .premium, .pulkovo, .revo, .primo: try await publicHistory(track: track, before: cursor)
        }
    }

    func publicHistory(track: RaceTrack, before cursor: Int?) async throws -> ArchivePage {
        if track == .primo { return try await primo.history(before: cursor) }
        return try await timing.history(track: track, before: cursor)
    }

    func results(track: RaceTrack, heat: HeatSummary) async throws -> HeatDetails {
        if track == .primo { return try await primo.results(for: heat.id) }
        if heat.source == .kartChronoArchive {
            return try await kartChrono.results(for: heat)
        }
        return try await timing.results(track: track, heatID: heat.id)
    }

    func startTime(track: RaceTrack, heatID: Int) async throws -> Date? {
        if track == .primo { return try await primo.startTime(for: heatID) }
        return try await timing.startTime(track: track, heatID: heatID)
    }

    func pilotSearchPage(track: RaceTrack, before cursor: Int?) async throws -> (ArchivePage, [Pilot]) {
        if track == .primo { return (try await primo.history(before: cursor), []) }
        return try await timing.pilotSearchPage(track: track, before: cursor)
    }

    func protocolPilots(track: RaceTrack, heatID: Int) async throws -> [Pilot] {
        if track == .primo { return [] }
        return try await timing.protocolPilots(track: track, heatID: heatID)
    }
}

struct PilotArchiveLinkResolver {
    let archive: any RaceArchive
    let accounts: any ActivityBoxAccounts
    let catalog: any PilotCatalog

    func resolve(_ pilot: Pilot, matchedBy lookup: ArchiveRacePilotLookup, raceID: String?,
                 published: [ActivityBoxPilotRanking]? = nil) async throws -> ActivityBoxFavoritePilot? {
        guard pilot.reference.track == lookup.track, let day = ArchiveTime.day(containing: lookup.startedAt) else { return nil }
        let names = Set([lookup.finish.name, pilot.name, pilot.nickname].compactMap { $0 }.map(Self.normalizedName))
        let windows = ActivityBoxRankingTime.raceWindows(start: lookup.startedAt, end: lookup.startedAt.addingTimeInterval(12 * 60))
        let records = if let published { published } else {
            try await accounts.publishedPilotRecords(on: lookup.track, during: windows + [day], raceID: raceID)
        }
        var ids = try await verifiedIDs(in: records, for: pilot, names: names)
        if ids.isEmpty, published == nil {
            let other = try await otherRaceRecords(for: pilot, near: lookup.startedAt, raceID: raceID)
            ids = try await verifiedIDs(in: other, for: pilot, names: names)
        }
        guard ids.count == 1, let id = ids.first else { return nil }
        return ActivityBoxFavoritePilot(track: lookup.track, id: id, name: lookup.finish.name)
    }

    private func verifiedIDs(in records: [ActivityBoxPilotRanking], for pilot: Pilot, names: Set<String>) async throws -> Set<String> {
        let named = records.filter { names.contains(Self.normalizedName($0.displayName)) }
        let candidates = named.compactMap { record in record.pilotID.map { (id: $0, record: record) } }
        let byID = Dictionary(grouping: candidates, by: \.id)
        guard byID.count <= 3 else { return [] }
        var ids: Set<String> = []
        for (id, entries) in byID {
            let recent = entries.sorted { ($0.record.recordedAt ?? .distantPast) > ($1.record.recordedAt ?? .distantPast) }
            for entry in recent.prefix(3) {
                try Task.checkCancellation()
                if try await archive.heat(matching: entry.record, for: pilot) != nil {
                    ids.insert(id)
                    break
                }
            }
        }
        return ids
    }

    private func otherRaceRecords(for pilot: Pilot, near start: Date, raceID: String?) async throws -> [ActivityBoxPilotRanking] {
        let profile = try await catalog.profile(pilot.reference, period: .fortnight)
        let track = pilot.reference.track
        var seen: Set<Int> = []
        let anchors = profile.results.filter { result in
            guard let date = result.date, abs(date.timeIntervalSince(start)) >= 120 else { return false }
            return result.counterpart?.kind == .kart && seen.insert(result.heat.id).inserted
        }.prefix(2)
        let windows = anchors.flatMap { entry in
            entry.date.map { ActivityBoxRankingTime.raceWindows(start: $0, end: $0.addingTimeInterval(6 * 60)) } ?? []
        }
        let records = try await accounts.publishedPilotRecords(on: track, during: windows, raceID: raceID)
        return records.filter { record in
            guard let kart = ActivityBoxKartRecord.kartNumber(record.kart), let time = record.lapTime else { return false }
            return anchors.contains { $0.lapTime == time && $0.counterpart?.id.description == kart }
        }
    }

    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func resolve(_ pilot: ActivityBoxFavoritePilot, victories: [ActivityBoxRaceSummary]) async -> Pilot? {
        var seenRaces: Set<String> = []
        let races = victories.filter { $0.winnerPilotID == pilot.id && seenRaces.insert($0.id).inserted }
        guard races.count >= 2 else { return nil }
        var evidence: [Int: Pilot] = [:]
        for race in races.prefix(3) {
            guard !Task.isCancelled else { return nil }
            if let match = await matchingHeat(for: race, on: pilot.track) { evidence[match.id] = match.pilot }
        }
        guard evidence.count >= 2, let first = evidence.values.first,
              evidence.values.allSatisfy({ $0.reference == first.reference }) else { return nil }
        return first
    }

    private func matchingHeat(for race: ActivityBoxRaceSummary, on track: RaceTrack) async -> (id: Int, pilot: Pilot)? {
        guard let start = race.startedAt, let name = race.winnerName else { return nil }
        async let activity = try? accounts.race(race, on: track)
        async let nearby = try? archive.heats(on: track, near: start)
        guard let details = await activity, let nearby = await nearby,
              let winner = PilotRaceMatch.winner(in: details, named: name),
              let lap = ArchiveTime.milliseconds(winner.bestLap) else { return nil }
        guard nearby.count == 1, let heat = nearby.first,
              let published = try? await archive.results(track: track, heat: heat),
              let winner = PilotRaceMatch.winner(in: published, named: name),
              ArchiveTime.milliseconds(winner.bestLap) == lap,
              let reference = winner.profile, reference.track == track, reference.kind == .driver else { return nil }
        return (heat.id, Pilot(reference: reference, name: winner.name, nickname: winner.nickname))
    }
}
