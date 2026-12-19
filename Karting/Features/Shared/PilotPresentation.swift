import Foundation

struct PilotPresentation {
    let name: String
    let track: RaceTrack
    let identity: PilotIdentity
    let preferredSource: ArchiveAPI?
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
                    preferredSource: matched == nil ? nil : .activityBox, isMe: isMe)
    }

    var canOpenProfile: Bool { identity.archive != nil || identity.activityBox != nil }

    @MainActor
    static func linkVerifiedArchiveProfile(_ pilot: Pilot, matchedBy lookup: ArchiveRacePilotLookup, raceID: String?,
                                           services: AppServices, library: PilotLibrary, published: [ActivityBoxPilotRanking]? = nil) async {
        guard !Task.isCancelled, library.hasActivityBoxSession(on: lookup.track),
              library.activityBoxPilot(for: pilot.reference) == nil else { return }
        let resolver = PilotArchiveLinkResolver(archive: services.archive, accounts: services.activityBoxAccounts, catalog: services.pilots)
        guard let activityBox = try? await resolver.resolve(pilot, matchedBy: lookup, raceID: raceID, published: published), !Task.isCancelled,
              library.hasActivityBoxSession(on: lookup.track), library.allowsAutoLink(activityBox) else { return }
        library.link(pilot, with: activityBox)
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
            library.link(archive, with: pilot)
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
