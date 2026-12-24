import KartingCore
import Foundation
import UIKit

struct PilotPresentation {
    let name: String
    let track: RaceTrack
    let identity: PilotIdentity
    let isMe: Bool

    @MainActor
    static func resolve(
        name: String, on track: RaceTrack, library: PilotLibrary, archive: Pilot? = nil, personID: String? = nil,
        confirmed: ActivityBoxFavoritePilot? = nil, matchingPersonalResult: Bool = false,
        racePortraits: ActivityBoxRacePortraits? = nil, kart: String? = nil, bestLap: Int? = nil, nickname: String? = nil
    ) -> Self {
        let explicit = personID.map { ActivityBoxFavoritePilot(track: track, id: $0, name: name) }
        let account = matchingPersonalResult ? library.account(on: track) : nil
        let raceMatches = [name, nickname].compactMap { $0 }.compactMap { racePortraits?.pilot(name: $0, kart: kart, bestLap: bestLap) }
        let linked = archive.flatMap { library.activityBoxPilot(for: $0.reference) }
        let ranked = raceMatches.first.flatMap { candidate -> ActivityBoxFavoritePilot? in
            guard racePortraits?.track == track, raceMatches.allSatisfy({ $0.id == candidate.id }),
                  linked == nil || linked?.id == candidate.id else { return nil }
            if let archive {
                guard library.allowsAutoLink(candidate) else { return nil }
                if let existing = library.archivePilot(for: candidate), existing.reference != archive.reference { return nil }
            }
            return candidate
        }
        let matched = explicit ?? confirmed ?? account ?? ranked
        let activityBox = matched ?? linked
        let isMe = matched.map(library.isMe) ?? (archive.map { library.isMe($0.reference) } ?? matchingPersonalResult)
        return Self(name: name, track: track, identity: PilotIdentity(archive: archive, activityBox: activityBox),
                    isMe: isMe)
    }

    var canOpenProfile: Bool { identity.archive != nil || identity.activityBox != nil }

    @MainActor
    static func linkVerifiedArchiveProfile(_ pilot: Pilot, matchedBy lookup: ArchiveRacePilotLookup, raceID: String?,
                                           services: AppServices, library: PilotLibrary, published: [ActivityBoxPilotRanking]? = nil,
                                           searchOtherRaces: Bool = true) async {
        guard !Task.isCancelled, library.hasActivityBoxSession(on: lookup.track),
              library.activityBoxPilot(for: pilot.reference) == nil else { return }
        let resolver = PilotArchiveLinkResolver(archive: services.archive, accounts: services.activityBoxAccounts, catalog: services.pilots)
        let owner = library.account(on: lookup.track)?.id
        let box = try? await resolver.resolve(pilot, matchedBy: lookup, raceID: raceID, published: published,
                                              searchOtherRaces: searchOtherRaces)
        guard !Task.isCancelled, library.hasActivityBoxSession(on: lookup.track), owner == library.account(on: lookup.track)?.id else { return }
        if let box {
            library.rememberConfirmed([PilotLink(archive: pilot, activityBox: box)], on: lookup.track)
        } else if published == nil, searchOtherRaces {
            // The results screen batches this lookup for the whole grid.
            let links = await RacePilotEvidence.historyLinks(for: [pilot], on: lookup.track, start: lookup.startedAt,
                                                             excluding: raceID, services: services)
            guard !Task.isCancelled, owner == library.account(on: lookup.track)?.id else { return }
            library.rememberConfirmed(links, on: lookup.track)
        }
    }
}

struct PilotCardDetails {
    enum Kind { case directory, ranking }

    let kind: Kind
    let pilot: ActivityBoxFavoritePilot
    let sources: [DataSource]
    let facts: [ResultFact]
    let periodResults: [ResultFact]
    let victories: [ActivityBoxRaceSummary]
    let appearances: [ActivityBoxRaceSummary]

    init(directory: ActivityBoxDirectoryPilot, on track: RaceTrack) {
        kind = .directory
        pilot = ActivityBoxFavoritePilot(track: track, id: directory.id, name: directory.name)
        sources = directory.dataSources
        var facts: [ResultFact] = []
        if !directory.otherNames.isEmpty {
            facts.append(ResultFact(label: String(localized: "Другие имена"), value: directory.otherNames.joined(separator: ", ")))
        }
        if let lap = directory.bestLap {
            facts.append(ResultFact(label: String(localized: "Лучший опубликованный круг"), value: ArchiveTime.formatted(lap)))
        }
        if let date = directory.lastSeen {
            facts.append(ResultFact(label: String(localized: "Последний результат в Activity Box"), value: date.formatted(ArchiveTime.displayDate)))
        }
        self.facts = facts
        periodResults = directory.lapTimes
        victories = directory.victories
        appearances = []
    }

    init(pilot: ActivityBoxFavoritePilot, ranking: ActivityBoxPilotRanking, range: String, times: [ResultFact]) {
        kind = .ranking
        self.pilot = pilot
        sources = [.activityBoxRanking]
        var facts = [
            ResultFact(label: "Период", value: range),
            ResultFact(label: "Место", value: String(ranking.position))
        ]
        if let time = ranking.lapTime { facts.append(ResultFact(label: String(localized: "Круг"), value: ArchiveTime.formatted(time))) }
        if let kart = ranking.kart, !kart.isEmpty { facts.append(ResultFact(label: String(localized: "Карт"), value: kart)) }
        if let date = ranking.recordedAt {
            facts.append(ResultFact(label: "Дата", value: date.formatted(ArchiveTime.displayDate)))
        }
        self.facts = facts
        periodResults = times
        victories = []
        appearances = []
    }

    init(protocols: ActivityBoxProtocolPilotMatch, on track: RaceTrack) {
        kind = .directory
        pilot = ActivityBoxFavoritePilot(track: track, id: protocols.id, name: protocols.name)
        sources = [.activityBoxProtocol]
        facts = []
        periodResults = []
        victories = []
        appearances = protocols.races
    }

    enum Load {
        case ready(PilotCardDetails)
        case unavailable(String)
    }

    @MainActor
    static func load(_ pilot: ActivityBoxFavoritePilot, using accounts: any ActivityBoxAccounts) async throws -> Load {
        guard let directory = try await accounts.pilotDirectory(on: pilot.track) else {
            return .unavailable(String(localized: "Войдите в Activity Box во вкладке «Профиль»."))
        }
        guard let match = directory.pilots.first(where: { $0.id == pilot.id }) else {
            if let protocols = try? await accounts.personalProtocols(on: pilot.track, limit: ActivityBoxProtocolPilotMatch.recentProtocolLimit),
               let match = ActivityBoxProtocolPilotMatch.find(pilot.id, in: protocols).first(where: { $0.id == pilot.id }) {
                return .ready(Self(protocols: match, on: pilot.track))
            }
            return .unavailable(String(localized: "Пилот пока отсутствует в каталоге."))
        }
        return .ready(Self(directory: match, on: pilot.track))
    }

    @MainActor
    func linkPublicProfile(using services: AppServices, library: PilotLibrary) async {
        guard victories.count >= 2, library.archivePilot(for: pilot) == nil, library.allowsAutoLink(pilot) else { return }
        let resolver = PilotArchiveLinkResolver(archive: services.archive, accounts: services.activityBoxAccounts, catalog: services.pilots)
        if let archive = await resolver.resolve(pilot, victories: victories), !Task.isCancelled, library.allowsAutoLink(pilot) {
            library.rememberConfirmed([PilotLink(archive: archive, activityBox: pilot)], on: pilot.track)
        }
    }
}

struct PersonalPilotPresentation {
    let editableProfile: ActivityBoxProfile?
    let name: String
    let alias: String?
    let memberSince: Date?
    let statistics: [ResultFact]
    let hasRaceCount: Bool
    let hasBestLap: Bool
    let hasWinCount: Bool
    let memberships: [ResultFact]
    let races: [ActivityBoxRaceSummary]
    let historyUnavailable: Bool

    init(account: ActivityBoxAccount) {
        let profile = account.profile
        editableProfile = profile.allowEdit == true ? profile : nil
        name = profile.displayName
        alias = profile.alias.flatMap { $0.isEmpty || $0 == profile.displayName ? nil : $0 }
        memberSince = profile.memberSinceDate
        let bestLap = ArchiveTime.milliseconds(profile.bestTime).map(ArchiveTime.formatted)
        hasRaceCount = profile.finishedRaces != nil
        hasBestLap = bestLap != nil
        hasWinCount = profile.firstPlaces != nil
        let facts: [(String, String?)] = [
            (String(localized: "Заездов"), profile.finishedRaces.map(String.init)),
            (String(localized: "Лучший круг"), bestLap),
            (String(localized: "Последний заезд"), profile.latestRaceDate?.formatted(ArchiveTime.displayDate)),
            (String(localized: "Первые места"), profile.firstPlaces.map(String.init)),
            (String(localized: "Вторые места"), profile.secondPlaces.map(String.init)),
            (String(localized: "Третьи места"), profile.thirdPlaces.map(String.init))
        ]
        statistics = facts.compactMap { label, value in value.map { ResultFact(label: label, value: $0) } }
        memberships = (profile.memberships ?? []).compactMap { membership in
            guard let name = membership.name, !name.isEmpty else { return nil }
            let expiration = membership.expiration.map { String(localized: "до \($0.formatted(ArchiveTime.displayDate))") }
            return ResultFact(label: name, value: expiration ?? "")
        }
        races = account.races.sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
        historyUnavailable = account.historyUnavailable
    }
}

extension RaceResultPresentation {
    func lookupEnd(from start: Date) -> Date {
        let limit = start.addingTimeInterval(30 * 60)
        let laps = drivers.flatMap(\.lapResults)
        let lastStamp = laps.compactMap(\.recordedAt).filter { $0 >= start && $0 <= limit }.max()
        let durations = drivers.map { driver in
            driver.lapResults.filter(\.countsForRace).compactMap(\.time).reduce(0.0) { $0 + Double($1) / 1000 }
        }
        let estimate = start.addingTimeInterval(max(60, durations.max() ?? 0))
        return min(limit, max(lastStamp ?? start, estimate))
    }
}

struct RacePilotEvidence {
    let pilots: [Int: Pilot]
    let karts: [Int: String]
    let records: [ActivityBoxPilotRanking]
    let portraits: ActivityBoxRacePortraits
    let archiveFailed: Bool
    let rankingFailed: Bool
    let lapMatches: Int

    func archiveResults(in race: RaceResultPresentation, start: Date) -> [PilotResultIndex.Result] {
        race.drivers.compactMap { driver in
            guard let reference = driver.profile ?? pilots[driver.id]?.reference,
                  driver.activityBoxPersonID == nil, driver.id != race.personalDriverID else { return nil }
            let kart = ActivityBoxKartRecord.kartNumber(driver.kartForBestLap) ?? karts[driver.id]
            return PilotResultIndex.Result(name: driver.name, date: start, kart: kart,
                                           lap: ArchiveTime.milliseconds(driver.bestLap), reference: reference)
        }
    }

    static func load(_ race: RaceResultPresentation, start: Date, raceID: String?, services: AppServices) async -> Self {
        let track = race.summary.track
        let windows = ActivityBoxRankingTime.raceWindows(start: start, end: race.lookupEnd(from: start))
        let day = ArchiveTime.day(containing: start).map { [$0] } ?? []
        let entries = race.drivers.compactMap { result in
            result.profile == nil ? PilotRaceMatch.Finish(result).map { (result.id, $0) } : nil
        }
        let targets = Dictionary(entries, uniquingKeysWith: { first, _ in first })
        async let published = try? services.activityBoxAccounts.publishedPilotRecords(on: track, during: windows + day, raceID: raceID)
        async let archived = try? services.archive.matchedDrivers(on: track, startedAt: start, name: race.summary.title, matching: targets)
        let (matches, ranking) = await (archived, published)
        let drivers = matches ?? [:]
        let pilots = drivers.compactMapValues { driver in
            driver.profile.map { Pilot(reference: $0, name: driver.name, nickname: driver.nickname) }
        }
        let karts = drivers.compactMapValues(\.kartForBestLap)
        let finishes = race.drivers.compactMap { driver -> PilotRaceMatch.Finish? in
            guard var finish = PilotRaceMatch.Finish(driver) else { return nil }
            finish.kart = ActivityBoxKartRecord.kartNumber(driver.kartForBestLap) ?? karts[driver.id]
            return finish
        }
        let portraits = ActivityBoxRacePortraits(track: track, startedAt: start, records: ranking ?? [], windows: windows, finishes: finishes)
        let byLaps = drivers.count { targets[$0.key]?.matches($0.value) == false }
        return Self(pilots: pilots, karts: karts, records: ranking ?? [], portraits: portraits,
                    archiveFailed: matches == nil, rankingFailed: ranking == nil, lapMatches: byLaps)
    }
}

// Read-only diagnostics. Never export names, account IDs, photos or credentials.
@MainActor
enum PilotCoverage {
    static func report(_ races: [ActivityBoxRaceSummary], on track: RaceTrack, services: AppServices,
                       library: PilotLibrary) async throws -> String {
        let accounts = services.activityBoxAccounts
        let sample = races.sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }.prefix(5)
        var lines = ["Activity Box · \(track.rawValue) · first pass · \(sample.count) races"]
        var ids = Set<String>()
        var archives = Set<TimingProfileReference>()
        for (index, race) in sample.enumerated() {
            try Task.checkCancellation()
            let prefix = "#\(index + 1)"
            guard let start = race.startedAt,
                  let details = try? await RaceDestination.activityBox(track, race).results(using: services) else {
                lines.append("\(prefix) · protocol or start unavailable")
                continue
            }
            let evidence = await RacePilotEvidence.load(details, start: start, raceID: race.id, services: services)
            var found = 0
            var publicCount = 0
            var savedCount = 0
            var unresolved = [String]()
            for driver in details.drivers {
                let archive = evidence.pilots[driver.id]
                if let archive {
                    archives.insert(archive.reference)
                    publicCount += 1
                    if library.activityBoxPilot(for: archive.reference) != nil { savedCount += 1 }
                }
                let pilot = PilotPresentation.resolve(name: driver.name, on: track, library: library, archive: archive,
                    personID: driver.activityBoxPersonID, matchingPersonalResult: driver.id == details.personalDriverID,
                    racePortraits: evidence.portraits, kart: ActivityBoxKartRecord.kartNumber(driver.kartForBestLap) ?? evidence.karts[driver.id],
                    bestLap: ArchiveTime.milliseconds(driver.bestLap), nickname: driver.nickname)
                if let box = pilot.identity.activityBox {
                    ids.insert(box.id)
                    found += 1
                } else {
                    let reason = archive != nil ? "archive only" : "no match"
                    unresolved.append("\(driver.position ?? "?") \(reason)")
                }
            }
            let archive = evidence.archiveFailed ? "error" : "\(publicCount) (+\(evidence.lapMatches) via laps)"
            let ranking = evidence.rankingFailed ? "error" : String(evidence.records.count)
            lines.append("\(prefix) · AB \(found)/\(details.drivers.count) · archive \(archive) · saved \(savedCount) · records \(ranking)")
            if !unresolved.isEmpty { lines.append(unresolved.joined(separator: ", ")) }
        }
        try Task.checkCancellation()
        lines.append("Distinct IDs · archive \(archives.count) · AB \(ids.count)")
        guard !ids.isEmpty else { return lines.joined(separator: "\n") }
        let directory = try? await accounts.pilotDirectory(on: track)
        if let directory {
            lines.append("In directory · \(ids.intersection(directory.pilots.map(\.id)).count)/\(ids.count)")
        } else {
            lines.append("Directory unavailable")
        }
        var photos = 0
        for id in ids.sorted() {
            try Task.checkCancellation()
            if let data = await accounts.racingPortrait(personID: id, on: track), UIImage(data: data) != nil { photos += 1 }
        }
        lines.append("Photos loaded · \(photos)/\(ids.count)")
        return lines.joined(separator: "\n")
    }
}

extension RacePilotEvidence {
    // Names only prioritize which protocols to read. A link requires the same archive driver in both races.
    static func relatedRaces(_ history: [ActivityBoxRaceSummary], targets: [Pilot], start: Date,
                             excluding raceID: String?) -> [ActivityBoxRaceSummary] {
        let names = Set(targets.flatMap { [$0.name, $0.nickname] }.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var seen = Set<String>()
        let nearby = history.filter { race in
            guard let date = race.startedAt, race.id != raceID, abs(date.timeIntervalSince(start)) >= 60 else { return false }
            return seen.insert(race.id).inserted
        }.sorted { abs(($0.startedAt ?? .distantPast).timeIntervalSince(start)) < abs(($1.startedAt ?? .distantPast).timeIntervalSince(start)) }
        let wins = nearby.filter { race in
            guard let winner = race.winnerName, race.winnerPilotID != nil else { return false }
            return names.contains(winner.lowercased())
        }
        let others = nearby.filter { race in
            guard let date = race.startedAt, abs(date.timeIntervalSince(start)) <= 3 * 3600 else { return false }
            return !wins.contains { $0.id == race.id }
        }
        return Array((wins + others).prefix(3))
    }

    static func historyLinks(for pilots: [Pilot], on track: RaceTrack, start: Date, excluding raceID: String?,
                             services: AppServices) async -> [PilotLink] {
        let targets = pilots.filter { $0.reference.track == track && $0.reference.kind == .driver }
        guard !targets.isEmpty, !Task.isCancelled else { return [] }
        let history = (try? await services.activityBoxAccounts.recentRaces(on: track)) ?? []
        let references = Set(targets.map(\.reference))
        var links: [PilotLink] = []
        for race in relatedRaces(history, targets: targets, start: start, excluding: raceID) {
            guard !Task.isCancelled else { return [] }
            guard let date = race.startedAt,
                  let details = try? await RaceDestination.activityBox(track, race).results(using: services) else { continue }
            let evidence = await load(details, start: date, raceID: race.id, services: services)
            links += evidence.verifiedLinks(in: details.drivers, for: references)
        }
        let found = Set(links.map(\.archive.reference))
        let remaining = targets.filter { !found.contains($0.reference) }
        let resolver = PilotArchiveLinkResolver(archive: services.archive, accounts: services.activityBoxAccounts, catalog: services.pilots)
        links += await resolver.additionalLinks(for: remaining, on: track, start: start, raceID: raceID)
        return links
    }

    func verifiedLinks(in drivers: [DriverResult], for targets: Set<TimingProfileReference>) -> [PilotLink] {
        drivers.compactMap { driver in
            guard let archive = pilots[driver.id], archive.reference.track == portraits.track,
                  targets.contains(archive.reference) else { return nil }
            let kart = ActivityBoxKartRecord.kartNumber(driver.kartForBestLap) ?? karts[driver.id]
            let ranked = portraits.pilot(name: driver.name, kart: kart, bestLap: ArchiveTime.milliseconds(driver.bestLap))
            let direct = ActivityBoxPilotIdentity.id(driver.activityBoxPersonID)
            guard let id = direct ?? ranked?.id, ranked == nil || ranked?.id == id else { return nil }
            let box = ActivityBoxFavoritePilot(track: portraits.track, id: id, name: driver.name)
            return PilotLink(archive: archive, activityBox: box)
        }
    }
}

@MainActor @Observable
final class PilotArchiveLoader {
    private(set) var profile: TimingProfile?
    private(set) var history = PilotHistory()
    private(set) var error: String?
    private(set) var searching = false
    private(set) var incomplete = false

    func load(_ pilot: Pilot, services: AppServices, library: PilotLibrary, preview: Bool,
              snapshots: TabSnapshots? = nil) async {
        guard !searching, profile == nil || snapshots != nil else { return }
        let track = pilot.reference.track
        if profile == nil, let saved = snapshots?.profiles[track], saved.reference == pilot.reference {
            profile = saved.profile
            history = PilotHistory(profile: saved.profile)
        }
        error = nil
        do {
            let value = try await services.pilots.profile(pilot.reference, period: .fortnight)
            try Task.checkCancellation()
            snapshots?.profiles[track] = (pilot.reference, value)
            profile = value
            history = PilotHistory(profile: value)
            library.updateName(value.name, for: pilot.reference, nickname: pilot.nickname)
            index(pilot, library: library)
            if preview { await expand(pilot, services: services, library: library, firstDayOnly: true) }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func expand(_ pilot: Pilot, services: AppServices, library: PilotLibrary, firstDayOnly: Bool = false) async {
        guard !searching, history.hasMore else { return }
        searching = true
        incomplete = false
        defer { searching = false }
        let reference = pilot.reference
        do {
            // Resume unfinished protocols before scanning another day.
            let days = firstDayOnly ? Array(history.pendingDays.prefix(1)) : history.pendingDays
            var attempted = Set<Int>()
            var failures = 0
            for day in [nil] + days.map(Optional.some) {
                try Task.checkCancellation()
                if let day {
                    do {
                        let heats = try await services.pilots.listedHeats(for: reference, on: day)
                        try Task.checkCancellation()
                        history.add(heats, on: day)
                        failures = 0
                    } catch {
                        try Task.checkCancellation()
                        incomplete = true
                        failures += 1
                        if failures >= 3 { break }
                        continue
                    }
                }
                let pending = history.pendingHeats.values.filter { attempted.insert($0.id).inserted }
                for offset in stride(from: 0, to: pending.count, by: 3) {
                    try Task.checkCancellation()
                    await withTaskGroup(of: (Int, HeatDetails?).self) { group in
                        for heat in pending.dropFirst(offset).prefix(3) {
                            group.addTask { (heat.id, try? await services.archive.results(track: reference.track, heat: heat)) }
                        }
                        for await (id, details) in group where !Task.isCancelled {
                            if let details { history.apply(details, heatID: id, driver: reference) }
                        }
                    }
                }
                try Task.checkCancellation()
                if !pending.isEmpty { index(pilot, library: library) }
                if !history.pendingHeats.isEmpty { incomplete = true }
            }
        } catch {
            if !Task.isCancelled { incomplete = true }
        }
    }

    private func index(_ pilot: Pilot, library: PilotLibrary) {
        let rows = history.archive.values.compactMap { row -> PilotResultIndex.Result? in
            guard let kart = row.kart, kart.kind == .kart, kart.track == pilot.reference.track else { return nil }
            return PilotResultIndex.Result(name: profile?.name ?? pilot.displayName, date: row.date,
                                           kart: String(kart.id), lap: row.bestLap, reference: pilot.reference)
        }
        library.indexResults(on: pilot.reference.track, archive: rows)
    }
}
