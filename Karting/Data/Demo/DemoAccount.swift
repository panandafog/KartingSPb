import KartingCore
import Foundation

/// A signed-in, short-lived profile. Changes belong only to this instance.
actor DemoAccount: ActivityBoxAccounts {
    private let circuit: DemoCircuit
    let initialProfile: ActivityBoxProfile
    private var profile: ActivityBoxProfile
    private var portraits: [String: Data]
    private let summaries: [ActivityBoxRaceSummary]
    private let records: [ActivityBoxPilotRanking]

    init(circuit: DemoCircuit, portraits: [String: Data] = [:]) {
        self.circuit = circuit
        self.portraits = portraits
        let history = circuit.races.compactMap { race -> ActivityBoxRaceSummary? in
            guard let row = race.details.drivers.first(where: { $0.id == 1 }), let first = race.details.drivers.first else { return nil }
            return ActivityBoxRaceSummary(id: String(race.heat.id), name: race.heat.name, date: race.start.ISO8601Format(),
                                          bestTime: row.bestLap, bestTimeMs: nil, finishPosition: row.position.flatMap(Int.init),
                                          winner: first.name, winnerPersonID: .init(first.activityBoxPersonID))
        }
        summaries = history
        initialProfile = ActivityBoxProfile(personId: "1", allowEdit: true, alias: DemoCircuit.names[0], firstName: "Alex", name: "Vega",
                                     bestTime: history.compactMap(\.personalBestLap).min().map(ArchiveTime.formatted),
                                     finishedRaces: history.count, firstPlaces: history.filter { $0.finishPosition == 1 }.count,
                                     secondPlaces: history.filter { $0.finishPosition == 2 }.count,
                                     thirdPlaces: history.filter { $0.finishPosition == 3 }.count,
                                     memberSince: history.last?.date, latestRace: history.first?.date,
                                     memberships: [.init(name: "Demo Club", expires: circuit.now.addingTimeInterval(86400 * 30).ISO8601Format())])
        profile = initialProfile
        records = circuit.races.flatMap { race in
            race.details.drivers.map { row in
                ActivityBoxPilotRanking(position: row.position.flatMap(Int.init) ?? 0, participant: row.name,
                                        profileID: .init(row.activityBoxPersonID), kart: row.kart,
                                        date: race.start.ISO8601Format(), score: row.bestLap)
            }
        }
    }

    func account(on track: RaceTrack) -> ActivityBoxAccount? {
        ActivityBoxAccount(profile: profile, races: summaries, historyUnavailable: false,
                           raceLicenseQR: DemoCircuit.license, raceLicenseSignInCode: nil)
    }

    func updateProfile(_ change: ActivityBoxProfileChange, owner: String, on track: RaceTrack) throws {
        guard owner == profile.personId else { throw ArchiveError.format }
        switch change {
        case .fields(let fields):
            let value = fields.trimmed
            profile = ActivityBoxProfile(personId: owner, allowEdit: true, alias: value.alias, firstName: value.firstName,
                                         name: value.name, bestTime: profile.bestTime, finishedRaces: profile.finishedRaces,
                                         firstPlaces: profile.firstPlaces, secondPlaces: profile.secondPlaces, thirdPlaces: profile.thirdPlaces,
                                         memberSince: profile.memberSince, latestRace: profile.latestRace, memberships: profile.memberships)
        case .photo(let data):
            portraits[owner] = data
        }
    }

    func racingPortrait(personID: String, on track: RaceTrack) -> Data? { portraits[personID] }
    func recentRaces(on track: RaceTrack) -> [ActivityBoxRaceSummary]? { summaries }

    func personalProtocols(on track: RaceTrack, limit: Int?) -> [ActivityBoxProtocolEntry]? {
        let roster = circuit.pilots.map { ActivityBoxProtocolPilot(name: $0.displayName, personID: String($0.reference.id)) }
        return summaries.prefix(max(0, limit ?? summaries.count)).map { .init(race: $0, roster: roster) }
    }

    func enrichedProtocol(_ entry: ActivityBoxProtocolEntry, on track: RaceTrack) -> ActivityBoxProtocolEntry? { entry }

    func race(_ summary: ActivityBoxRaceSummary, on track: RaceTrack) throws -> HeatDetails {
        guard let race = circuit.races.first(where: { String($0.heat.id) == summary.id }) else { throw ArchiveError.format }
        return race.details
    }

    func raceCards(for raceID: String, on track: RaceTrack) throws -> RaceCards {
        guard let race = summaries.first(where: { $0.id == raceID }) else { throw ArchiveError.format }
        return RaceCards(text: [race.name, race.personalBestTime].compactMap { $0 }.joined(separator: " · "), images: nil)
    }

    private func leaderboard(_ range: ClosedRange<Date>?) -> [ActivityBoxPilotRanking] {
        let filtered = records.filter { range?.contains($0.recordedAt ?? .distantPast) ?? true }
        let best = Dictionary(grouping: filtered, by: \.pilotID).values.compactMap { rows in
            rows.min { ($0.lapTime ?? 0) < ($1.lapTime ?? 0) }
        }.sorted { ($0.lapTime ?? 0) < ($1.lapTime ?? 0) }
        return best.enumerated().map { index, row in
            ActivityBoxPilotRanking(position: index + 1, participant: row.participant, profileID: row.profileID,
                                    kart: row.kart, date: row.date, score: row.score)
        }
    }

    func pilotRankings(on track: RaceTrack, period: TimingPeriod?) -> [ActivityBoxPilotRanking]? {
        leaderboard(period.map { circuit.now.addingTimeInterval(-Double($0.days * 86400))...circuit.now })
    }

    func pilotDirectory(on track: RaceTrack) -> ActivityBoxPilotDirectory? {
        let windows = ActivityBoxRankingWindow.allCases.map { ($0, leaderboard($0.dates(at: circuit.now))) }
        return ActivityBoxPilotDirectory(rankings: .init(records: Dictionary(uniqueKeysWithValues: windows)),
                                         otherRecords: records, races: summaries)
    }

    func publishedPilotRecords(on track: RaceTrack, during windows: [ClosedRange<Date>], raceID: String?) -> [ActivityBoxPilotRanking] {
        records.filter { row in windows.contains { $0.contains(row.recordedAt ?? .distantPast) } }
    }

    func indexRankings(on track: RaceTrack, plan: PilotIndexPlan) -> [ActivityBoxPilotRanking]? { records }
    func racePortraits(on track: RaceTrack, startedAt: Date) -> ActivityBoxRacePortraits? { nil }
    func membershipStatus(on track: RaceTrack) -> ClubMembershipStatus { .init(hasMembership: true) }
    func messages(on track: RaceTrack) -> [ClubMessage] {
        [.init(title: "Demo Club", date: circuit.now.ISO8601Format(), text: String(localized: "Добро пожаловать в деморежим!"), isRead: false)]
    }

    func schedule(on track: RaceTrack) -> ClubDashboardItem.Schedule? { nil }
    func orders(on track: RaceTrack) -> [ClubOrder] { [] }
    func receipt(for bill: ClubOrder.Bill, on track: RaceTrack) throws -> Data { throw ArchiveError.format }

    // No real sign-in, storage or diagnostics in this session.
    func hasSavedSession(on track: RaceTrack) -> Bool { track == DemoCircuit.track }
    func cachedAccount(on track: RaceTrack) -> ActivityBoxAccount? { nil }
    func suggestedSignInEmail(for track: RaceTrack) -> String? { nil }
    func savedSignInCode(for email: String, on track: RaceTrack) -> String? { nil }
    func forgetSignInCode(for email: String, on track: RaceTrack) {}
    func needsSignInEmail(on track: RaceTrack) -> Bool { false }
    func rememberSignInEmail(_ email: String, on track: RaceTrack) {}
    func requestCode(email: String, device: ActivityBoxDeviceKind, on track: RaceTrack) throws { throw ArchiveError.format }
    func confirm(code: String, on track: RaceTrack, remember: Bool) throws { throw ArchiveError.format }
    func signIn(scannedQR: String, device: ActivityBoxDeviceKind, on track: RaceTrack, remember: Bool) throws {
        throw ArchiveError.format
    }
    func signIn(withSavedCode code: String, email: String, device: ActivityBoxDeviceKind, on track: RaceTrack, remember: Bool) throws {
        throw ArchiveError.format
    }
    func signOut(on track: RaceTrack) {}
    func raceLicenseDebugReport(on track: RaceTrack) -> String { "" }
    func probePilotProfile(in race: ActivityBoxRaceSummary, on track: RaceTrack, result: DriverResult,
                           observedRaces: [ActivityBoxObservedRace], archive: any RaceArchive) -> String { "" }
}

extension DemoCircuit: ActivityBoxAccessChecking, ActivityBoxKartObservations, ActivityBoxObservedRaces, PrimoLiveDetailsSource {
    func checkAccess() -> [ActivityBoxAccessCheck] { [] }
    func kartStatistics(for period: TimingPeriod, on track: RaceTrack) -> [ActivityBoxObservedKart] { [] }
    func recordedRaces(on track: RaceTrack) -> [ActivityBoxObservedRace] { [] }
    func archivedKartStatistics(on track: RaceTrack) -> [ActivityBoxObservedKart] { [] }
    func kartHistory(for kart: String, on track: RaceTrack) -> [ActivityBoxKartRace] { [] }
    func details(for reference: PrimoLiveDriverReference, lapLimit: Int) throws -> PrimoLiveDriverDetails { throw ArchiveError.format }
}
