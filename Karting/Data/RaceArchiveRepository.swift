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
                 published: [ActivityBoxPilotRanking]? = nil, searchOtherRaces: Bool = true) async throws -> ActivityBoxFavoritePilot? {
        guard pilot.reference.track == lookup.track, let day = ArchiveTime.day(containing: lookup.startedAt) else { return nil }
        let names = Set([lookup.finish.name, pilot.name, pilot.nickname].compactMap { $0 }.map(Self.normalizedName))
        let windows = ActivityBoxRankingTime.raceWindows(start: lookup.startedAt, end: lookup.startedAt.addingTimeInterval(12 * 60))
        let records = if let published { published } else {
            try await accounts.publishedPilotRecords(on: lookup.track, during: windows + [day], raceID: raceID)
        }
        var ids = try await verifiedIDs(in: records, for: pilot, names: names)
        if ids.isEmpty, searchOtherRaces {
            let profile = try await catalog.profile(pilot.reference, period: .fortnight)
            let other = try await otherRaceRecords(for: pilot, profile: profile, near: lookup.startedAt, raceID: raceID)
            ids = try await verifiedIDs(in: other, for: pilot, names: names)
            if ids.isEmpty, published == nil {
                ids = try await historicalIDs(for: pilot, profile: profile, excluding: lookup.startedAt)
            }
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

    private func otherRaceRecords(for pilot: Pilot, profile: TimingProfile, near start: Date,
                                  raceID: String?) async throws -> [ActivityBoxPilotRanking] {
        let track = pilot.reference.track
        var seen: Set<Int> = []
        let eligible = profile.results.filter { result in
            guard let date = result.date, abs(date.timeIntervalSince(start)) >= 120 else { return false }
            return result.counterpart?.kind == .kart && result.counterpart?.track == track && result.lapTime > 0
        }
        let fastest = eligible.sorted { $0.lapTime < $1.lapTime }
        let newest = eligible.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        let anchors = (fastest.prefix(2) + newest).filter { seen.insert($0.heat.id).inserted }.prefix(4)
        guard !anchors.isEmpty else { return [] }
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

extension PilotArchiveLinkResolver {
    // A broad leaderboard can omit a pilot whose result appears in a shorter time slot.
    static func precedingSlots(_ start: Date) -> [ClosedRange<Date>] {
        (1...6).map { slot in
            let from = start.addingTimeInterval(-Double(slot * 900))
            return from...from.addingTimeInterval(900)
        }
    }

    func additionalLinks(for pilots: [Pilot], on track: RaceTrack, start: Date, raceID: String?) async -> [PilotLink] {
        let targets = pilots.filter { $0.reference.track == track && $0.reference.kind == .driver }
        guard !targets.isEmpty, !Task.isCancelled else { return [] }
        let records = (try? await accounts.publishedPilotRecords(on: track, during: Self.precedingSlots(start), raceID: raceID)) ?? []
        var links: [PilotLink] = []
        for pilot in targets {
            guard !Task.isCancelled else { return [] }
            let names = Set([pilot.name, pilot.nickname].compactMap { $0 }.map(Self.normalizedName))
            guard !names.isEmpty else { continue }
            do {
                var ids = try await verifiedIDs(in: records, for: pilot, names: names)
                if ids.isEmpty {
                    let candidates = records.filter { names.contains(Self.normalizedName($0.displayName)) }
                    guard candidates.contains(where: { $0.pilotID != nil }) else { continue }
                    ids = try await calendarIDs(for: pilot, candidates: candidates)
                }
                guard ids.count == 1, let id = ids.first else { continue }
                let box = ActivityBoxFavoritePilot(track: track, id: id, name: pilot.nickname ?? pilot.displayName)
                links.append(PilotLink(archive: pilot, activityBox: box))
            } catch is CancellationError {
                return []
            } catch {
                continue
            }
        }
        return links
    }

    private func calendarIDs(for pilot: Pilot, candidates: [ActivityBoxPilotRanking]) async throws -> Set<String> {
        let profile = try await catalog.profile(pilot.reference, period: .fortnight)
        let track = pilot.reference.track
        let results = profile.results.filter { $0.counterpart?.kind == .kart && $0.counterpart?.track == track }
        // A scheduled slot can precede the actual start. Check the exact heat listed on the public profile.
        let matched = Self.calendarMatches(candidates, results: results)
        var ids = Set<String>()
        for (heatID, record) in matched.sorted(by: { $0.key > $1.key }).prefix(4) {
            try Task.checkCancellation()
            guard let heat = results.first(where: { $0.heat.id == heatID })?.heat, let id = record.pilotID else { continue }
            let details = try await archive.results(track: track, heat: heat)
            if details.confirms(record, for: pilot) { ids.insert(id) }
        }
        return ids
    }

    static func calendarMatches(_ candidates: [ActivityBoxPilotRanking], results: [TimingProfileResult]) -> [Int: ActivityBoxPilotRanking] {
        var groups: [Int: [ActivityBoxPilotRanking]] = [:]
        for record in candidates {
            guard let time = record.lapTime, let kart = ActivityBoxKartRecord.kartNumber(record.kart),
                  let stamp = record.recordedAt else { continue }
            let heats = Set(results.compactMap { row -> Int? in
                guard let date = row.date, (-3600...1800).contains(stamp.timeIntervalSince(date)),
                      row.lapTime == time, row.counterpartName == kart || row.counterpart?.id.description == kart else { return nil }
                return row.heat.id
            })
            if heats.count == 1, let id = heats.first { groups[id, default: []].append(record) }
        }
        let all = groups.values.flatMap { $0 }
        guard Set(all.map(\.pilotID)).count == 1, all.first?.pilotID != nil else { return [:] }
        return groups.compactMapValues(\.first)
    }
}

extension PilotArchiveLinkResolver {
    // The profile table can be empty even when the calendar lists many race days.
    static func unlistedDays(in profile: TimingProfile, excluding start: Date) -> [Date] {
        let dates = profile.results.compactMap(\.date)
        let current = ArchiveTime.day(containing: start)?.lowerBound
        var seen = Set(dates.compactMap { ArchiveTime.day(containing: $0)?.lowerBound })
        let days = profile.activityDays.sorted(by: >).compactMap { date -> Date? in
            guard let day = ArchiveTime.day(containing: date)?.lowerBound, seen.insert(day).inserted else { return nil }
            return day
        }
        // A pilot may have several heats on their only visit.
        return days.filter { $0 != current } + days.filter { $0 == current }
    }

    // Only on a single pilot lookup. Avoid scanning the calendar for every driver on a grid.
    private func historicalIDs(for pilot: Pilot, profile: TimingProfile, excluding start: Date) async throws -> Set<String> {
        let track = pilot.reference.track
        var heats: [HeatSummary] = []
        var seen = Set<Int>()
        for day in Self.unlistedDays(in: profile, excluding: start).prefix(2) {
            try Task.checkCancellation()
            let listed = try await catalog.listedHeats(for: pilot.reference, on: day)
            for heat in listed where seen.insert(heat.id).inserted {
                guard let date = ArchiveTime.date("\(heat.date) \(heat.time)", format: "dd.MM.yyyy HH:mm"),
                      abs(date.timeIntervalSince(start)) >= 120 else { continue }
                heats.append(heat)
                break
            }
        }
        var proofs: [HeatDetails] = []
        var windows: [ClosedRange<Date>] = []
        for heat in heats {
            try Task.checkCancellation()
            let details = try await archive.results(track: track, heat: heat)
            guard let date = details.startedAt, abs(date.timeIntervalSince(start)) >= 120,
                  details.drivers.contains(where: { $0.profile == pilot.reference }) else { continue }
            proofs.append(details)
            windows += Self.visitWindows(date)
            windows += ActivityBoxRankingTime.raceWindows(start: date, end: date.addingTimeInterval(600))
        }
        guard !windows.isEmpty else { return [] }
        let rows = try await accounts.publishedPilotRecords(on: track, during: windows, raceID: nil)
        return Self.historicalIDs(for: pilot, heats: proofs, records: rows)
    }

    static func historicalIDs(for pilot: Pilot, heats: [HeatDetails], records: [ActivityBoxPilotRanking]) -> Set<String> {
        var ids = Set<String>()
        for heat in heats {
            let matches = records.filter { heat.confirms($0, for: pilot) }
            guard !matches.isEmpty else { continue }
            let candidates = Set(matches.map(\.pilotID))
            guard candidates.count == 1, let id = matches.first?.pilotID,
                  matches.allSatisfy({ row in heats.count { $0.confirms(row, for: pilot) } == 1 }) else { return [] }
            ids.insert(id)
        }
        return ids.count == 1 ? ids : []
    }
}

extension PilotArchiveLinkResolver {
    // Check one unlisted visit per driver. Reuse those dates for other drivers on the grid.
    static func visitPlan(_ profiles: [TimingProfileReference: TimingProfile], excluding start: Date) -> [(Date, Set<TimingProfileReference>)] {
        let current = ArchiveTime.day(containing: start)?.lowerBound
        var days: [Date: Set<TimingProfileReference>] = [:]
        var priority = Set<Date>()
        for (reference, profile) in profiles {
            let visits = unlistedDays(in: profile, excluding: start).filter { $0 != current }.prefix(2)
            if let first = visits.first { priority.insert(first) }
            for day in visits { days[day, default: []].insert(reference) }
        }
        return days.filter { priority.contains($0.key) }.sorted {
            return ($0.value.count, $0.key) > ($1.value.count, $1.key)
        }.map { ($0.key, $0.value) }
    }

    func calendarLinks(for pilots: [Pilot], on track: RaceTrack, excluding start: Date) async -> [PilotLink] {
        let budget = HTTPRequestBudget.current ?? HTTPRequestBudget(limit: 48)
        return await HTTPRequestBudget.$current.withValue(budget) {
            await searchCalendar(for: pilots, on: track, excluding: start)
        }
    }

    private func searchCalendar(for pilots: [Pilot], on track: RaceTrack, excluding start: Date) async -> [PilotLink] {
        var targets: [TimingProfileReference: Pilot] = [:]
        for pilot in pilots where pilot.reference.track == track && pilot.reference.kind == .driver {
            targets[pilot.reference] = pilot
        }
        guard !targets.isEmpty, !Task.isCancelled else { return [] }
        var profiles: [TimingProfileReference: TimingProfile] = [:]
        let references = targets.keys.sorted { $0.id < $1.id }.prefix(12)
        for offset in stride(from: 0, to: references.count, by: 3) {
            guard !Task.isCancelled else { return [] }
            await withTaskGroup(of: (TimingProfileReference, TimingProfile?).self) { group in
                for ref in references.dropFirst(offset).prefix(3) {
                    group.addTask { (ref, try? await catalog.profile(ref, period: .fortnight)) }
                }
                for await (ref, profile) in group { profiles[ref] = profile }
            }
        }
        var proofs: [HeatDetails] = []
        var records = Set<ActivityBoxPilotRanking>()
        var seen = Set<Int>()
        var budget = 8
        for (day, refs) in Self.visitPlan(profiles, excluding: start).prefix(8) {
            guard !Task.isCancelled, budget > 0 else { break }
            guard let listed = try? await catalog.listedHeats(for: refs, on: day) else { continue }
            let names = Set(refs.flatMap { [targets[$0]?.name, targets[$0]?.nickname, profiles[$0]?.name] }
                .compactMap { $0 }.map(Self.normalizedName))
            let heats = listed.values.compactMap(\.first).sorted { $0.id > $1.id }
            for heat in heats where seen.insert(heat.id).inserted {
                guard !Task.isCancelled, budget > 0 else { break }
                budget -= 1
                guard let time = ArchiveTime.date("\(heat.date) \(heat.time)", format: "dd.MM.yyyy HH:mm"),
                      let rows = try? await accounts.publishedPilotRecords(on: track, during: Self.visitWindows(time), raceID: nil)
                else { continue }
                let candidates = rows.filter { names.contains(Self.normalizedName($0.displayName)) }
                records.formUnion(candidates)
                guard candidates.contains(where: { $0.pilotID != nil }), !Task.isCancelled,
                      let details = try? await archive.results(track: track, heat: heat) else { continue }
                proofs.append(details)
            }
        }
        guard !Task.isCancelled else { return [] }
        return targets.values.compactMap { pilot in
            guard let id = Self.historicalIDs(for: pilot, heats: proofs, records: Array(records)).first else { return nil }
            let box = ActivityBoxFavoritePilot(track: track, id: id, name: pilot.nickname ?? pilot.displayName)
            return PilotLink(archive: pilot, activityBox: box)
        }
    }

    private static func visitWindows(_ start: Date) -> [ClosedRange<Date>] {
        [-3600.0, -1800, 0].map { offset in
            let from = start.addingTimeInterval(offset)
            return from...from.addingTimeInterval(1800)
        }
    }
}
