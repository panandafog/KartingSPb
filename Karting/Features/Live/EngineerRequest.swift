import Foundation
import KartingCore

// A one-race request is bound to the identity that was selected before the grid appeared.
struct EngineerRequest: Equatable {
    enum Profile: Equatable {
        case activityBox(String)
        case archive(Int)
        case primo(String)
        #if DEBUG
        case simulation
        case nextHeat(NextHeatWait)
        #endif
    }

    let scope: LiveTimingModel.Scope
    let profile: Profile

    var waitsForNextHeat: Bool {
        #if DEBUG
        if case .nextHeat = profile { return true }
        #endif
        return false
    }

    @MainActor static func own(in scope: LiveTimingModel.Scope, library: PilotLibrary, primo: PrimoSession) -> Self? {
        if scope.track == .primo {
            guard case .signedIn(let ranking) = primo.status else { return nil }
            return Self(scope: scope, profile: .primo(ranking.memberID))
        }
        if scope.signedIntoActivityBox, let account = library.account(on: scope.track) {
            return Self(scope: scope, profile: .activityBox(account.id))
        }
        guard let pilot = library.myProfile(on: scope.track) else { return nil }
        return Self(scope: scope, profile: .archive(pilot.reference.id))
    }
}

extension RaceEngineer {
    func timingReference(on track: RaceTrack, owner: String?, library: PilotLibrary) -> TimingProfileReference? {
        guard monitoredTrack == track, let pilot = timingPilot, pilot.activityBox.track == track,
              pilot.activityBox.id == owner, pilot.archive.reference.track == track,
              library.activityBoxPilot(for: pilot.archive.reference).map({ $0.id == owner }) ?? true else { return nil }
        return pilot.archive.reference
    }
}

extension EngineerRequest {
    static func previousPilot(on track: RaceTrack, owner: String, records: [ActivityBoxPilotRanking],
                              archive: any RaceArchive,
                              loadRankings: @Sendable () async -> [ActivityBoxPilotRanking]? = { nil }) async -> PilotLink? {
        var history = PreviousResults(track: track, owner: owner)
        do {
            if let cached = try await history.match(records, archive: archive) { return cached }
            guard !Task.isCancelled, let fresh = await loadRankings() else { return nil }
            return try await history.match(fresh, archive: archive)
        } catch {
            // Incomplete protocols cannot establish a unique match. Live timing still runs.
            return nil
        }
    }

    private struct PreviousResults {
        let track: RaceTrack
        let owner: String
        var visited = Set<Date>()
        var details = [Int: HeatDetails]()
        var evidence = Set<ActivityBoxPilotRanking>()

        mutating func match(_ records: [ActivityBoxPilotRanking], archive: any RaceArchive) async throws -> PilotLink? {
            try Task.checkCancellation()
            let dates = Set(records.filter { $0.pilotID == owner && $0.lapTime != nil }.compactMap(\.recordedAt))
            let slots = dates.sorted(by: >).prefix(2)
            guard !slots.isEmpty else { return nil }
            for slot in slots where visited.insert(slot).inserted {
                try Task.checkCancellation()
                let cursor = Int(slot.timeIntervalSince1970) + 1800
                let page = try await archive.publicHistory(track: track, before: cursor)
                // The scheduled slot can precede the actual start by several minutes.
                let heats = page.days.flatMap(\.heats).filter {
                    guard let date = ArchiveTime.date("\($0.date) \($0.time)", format: "dd.MM.yyyy HH:mm") else { return false }
                    return (-60...1200).contains(date.timeIntervalSince(slot))
                }
                guard heats.count <= 4 else { throw ArchiveError.format }
                for heat in heats where details[heat.id] == nil {
                    try Task.checkCancellation()
                    details[heat.id] = try await archive.results(track: track, heat: heat)
                }
            }

            // Evaluate all slots together. A refresh must not hide a conflicting cached identity.
            try Task.checkCancellation()
            evidence.formUnion(records.filter { row in row.recordedAt.map { slots.contains($0) } ?? false })
            let heats = Array(details.values)
            let pilots = heats.flatMap(\.drivers).compactMap { row in
                row.profile.map { Pilot(reference: $0, name: row.name, nickname: row.nickname) }
            }
            let lookup = PilotLookup(track: track, start: slots.first, scope: .personalRace)
            let links = lookup.links(for: pilots, heats: heats, records: Array(evidence))
            return links.first { $0.activityBox.id == owner }
        }
    }
}
