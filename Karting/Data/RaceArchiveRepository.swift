import KartingCore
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
        switch track.historyArchive {
        case .kartChrono: ArchivePage(days: try await kartChrono.history())
        case .timing, .kartCenter: try await publicHistory(track: track, before: cursor)
        }
    }

    func publicHistory(track: RaceTrack, before cursor: Int?) async throws -> ArchivePage {
        if track == .primo { return try await primo.history(before: cursor) }
        return try await timing.history(track: track, before: cursor)
    }

    func results(track: RaceTrack, heat: HeatSummary) async throws -> HeatDetails {
        switch track.archive(for: heat) {
        case .kartCenter: try await primo.results(for: heat.id)
        case .kartChrono: try await kartChrono.results(for: heat)
        case .timing: try await timing.results(track: track, heatID: heat.id)
        }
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

extension PilotArchiveLinkResolver {
    func search(_ request: PilotLookup, pilots: [Pilot], records: [ActivityBoxPilotRanking]) async -> [PilotLink] {
        // The grid already matched its own protocol. A standalone profile may
        // have only that one race, so let Core verify it along with older visits.
        let lookup = request.scope == .profile ? PilotLookup(track: request.track, start: nil, scope: .profile) : request
        let targets = lookup.targets(pilots, records: records)
        guard !targets.isEmpty, !Task.isCancelled else { return [] }
        let budget = HTTPRequestBudget.current ?? HTTPRequestBudget(limit: lookup.scope.archiveReads)
        let profiles = await HTTPRequestBudget.$current.withValue(budget) {
            await loadProfiles(targets, lookup: lookup, records: records)
        }
        var visits = lookup.visits(profiles, records: records)
        var proofs: [Int: HeatDetails] = [:]
        var attempted = Set<Int>()
        var requested = Set<Date>()
        var rankings = records
        while !Task.isCancelled {
            switch lookup.next(for: targets, visits: visits, proofs: proofs, records: rankings, attempted: attempted, requested: requested) {
            case .protocolPage(let visit):
                attempted.insert(visit.heat.id)
                let details = await HTTPRequestBudget.$current.withValue(budget) {
                    try? await archive.results(track: lookup.track, heat: visit.heat)
                }
                proofs[visit.heat.id] = details
            case .ranking(let start):
                requested.insert(start)
                let windows = PilotLookup.visitWindows(start)
                let more = try? await accounts.publishedPilotRecords(on: lookup.track, during: windows, raceID: nil)
                if let more, !more.isEmpty {
                    rankings += more
                    visits = lookup.visits(profiles, records: rankings)
                }
            case .finished(let links):
                return Task.isCancelled ? [] : links
            }
        }
        return []
    }

    private func loadProfiles(_ targets: [Pilot], lookup: PilotLookup, records: [ActivityBoxPilotRanking]) async -> PilotLookup.Profiles {
        var profiles = PilotLookup.Profiles()
        for offset in stride(from: 0, to: targets.count, by: 3) {
            guard !Task.isCancelled else { return [:] }
            await withTaskGroup(of: (TimingProfileReference, TimingProfile?).self) { group in
                for pilot in targets.dropFirst(offset).prefix(3) {
                    group.addTask { (pilot.reference, try? await catalog.profile(pilot.reference, period: .fortnight)) }
                }
                for await (ref, profile) in group { profiles[ref] = profile }
            }
        }
        let days = lookup.calendar(profiles, pilots: targets, records: records)
        for (day, refs) in days.prefix(lookup.scope.calendarDays) {
            guard !Task.isCancelled else { return [:] }
            guard let listed = try? await catalog.listedHeats(for: refs, on: day) else { continue }
            for (ref, heats) in listed where refs.contains(ref) {
                let profile = profiles[ref]
                let extra = heats.compactMap { heat -> TimingProfileResult? in
                    guard let date = ArchiveTime.date("\(heat.date) \(heat.time)", format: "dd.MM.yyyy HH:mm") else { return nil }
                    return TimingProfileResult(id: heat.id, heat: heat, lapTime: 0, date: date, when: "", counterpart: nil, counterpartName: nil)
                }
                profiles[ref] = TimingProfile(name: profile?.name ?? "", lapCount: nil, heatCount: nil, results: (profile?.results ?? []) + extra)
            }
        }
        return profiles
    }
}
