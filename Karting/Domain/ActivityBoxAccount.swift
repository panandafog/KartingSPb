import KartingCore
import Foundation

extension LiveRace {
    func memberComparison(track: RaceTrack, startedAt: Date, records: [ActivityBoxPilotRanking], windows: [ClosedRange<Date>]) -> String {
        let finishes = drivers.compactMap { driver in
            PilotRaceMatch.Finish(name: driver.name ?? "", position: driver.position, bestLap: driver.bestLap, kart: driver.kart)
        }
        let portraits = ActivityBoxRacePortraits(track: track, startedAt: startedAt, records: records,
                                                 windows: windows, finishes: finishes)
        let members = drivers.compactMap(\.diagnosticWebMemberID)
        let counts = Dictionary(grouping: members, by: { $0 })
        let rows = drivers.compactMap { driver -> (member: String, person: String)? in
            guard let member = driver.diagnosticWebMemberID, counts[member]?.count == 1,
                  let name = driver.name, let kart = ActivityBoxKartRecord.kartNumber(driver.kart),
                  let pilot = portraits.pilot(name: name, kart: kart, bestLap: driver.bestLap) else { return nil }
            return (member, pilot.id)
        }
        let unique = Dictionary(grouping: rows, by: { $0.person }).values.filter { $0.count == 1 }.compactMap(\.first)
        let equal = unique.filter { $0.member == $0.person }.count
        let duplicates = counts.values.filter { $0.count > 1 }.count
        return "M values=\(members.count) duplicate groups=\(duplicates) ranking rows=\(records.count) "
            + "comparable=\(unique.count) equal=\(equal) different=\(unique.count - equal)"
    }
}

enum ActivityBoxRankingWindow: CaseIterable, Hashable, Sendable {
    case allTime, fortnight, month, quarter, year

    var title: String {
        switch self {
        case .allTime: String(localized: "За всё время")
        case .fortnight: String(localized: "За последние 14 дней")
        case .month: String(localized: "14–30 дней назад")
        case .quarter: String(localized: "30–90 дней назад")
        case .year: String(localized: "90–365 дней назад")
        }
    }

    func dates(at now: Date) -> ClosedRange<Date>? {
        let days: ClosedRange<Int>
        switch self {
        case .allTime: return nil
        case .fortnight: days = 0...14
        case .month: days = 14...30
        case .quarter: days = 30...90
        case .year: days = 90...365
        }
        return now.addingTimeInterval(-Double(days.upperBound * 86_400))...now.addingTimeInterval(-Double(days.lowerBound * 86_400))
    }
}

struct ActivityBoxPilotSearchRecords: Sendable {
    let hasMissingWindows: Bool
    private let recordsByWindow: [ActivityBoxRankingWindow: [ActivityBoxPilotRanking]]

    init(records: [ActivityBoxRankingWindow: [ActivityBoxPilotRanking]]) {
        recordsByWindow = records
        hasMissingWindows = records.count != ActivityBoxRankingWindow.allCases.count
    }

    func lapTimes(for personID: String) -> [ResultFact] {
        guard let id = ActivityBoxPilotIdentity.id(personID) else { return [] }
        return ActivityBoxRankingWindow.allCases.compactMap { window in
            let entries = recordsByWindow[window] ?? []
            guard let time = entries.filter({ $0.pilotID == id }).compactMap(\.lapTime).min() else { return nil }
            return ResultFact(label: window.title, value: ArchiveTime.formatted(time))
        }
    }

    var publishedRecords: [ActivityBoxPilotRanking] {
        ActivityBoxRankingWindow.allCases.flatMap { recordsByWindow[$0] ?? [] }
    }
}

struct ActivityBoxObservedKart: Identifiable, Sendable {
    let id: String
    let bestLap: Int
    let averageLap: Int?
    let heatCount: Int

    static func statistics(_ bestLapsByHeat: [[String: Int]]) -> [Self] {
        let byKart = Dictionary(grouping: bestLapsByHeat.flatMap { $0 }, by: \.key)
        return byKart.compactMap { kart, entries in
            let times = entries.map(\.value)
            guard let best = times.min() else { return nil }
            let average = times.count > 1 ? times.reduce(0.0) { $0 + Double($1) } / Double(times.count) : nil
            return Self(id: kart, bestLap: best, averageLap: average.flatMap { Int(exactly: $0.rounded()) }, heatCount: times.count)
        }
    }
}

struct ActivityBoxProtocolEntry: Identifiable, Sendable {
    let race: ActivityBoxRaceSummary
    let roster: [ActivityBoxProtocolPilot]?

    var id: String { race.id }
    var participants: [String]? {
        roster.map { entries in
            var seen: Set<String> = []
            return entries.map(\.name).filter { seen.insert($0).inserted }
        }
    }

    func matches(_ text: String) -> Bool {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || race.displayName.localizedStandardContains(query)
            || matchingParticipants(query).isEmpty == false
    }

    func matchingParticipants(_ text: String) -> [String] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return (participants ?? [race.winnerName].compactMap { $0 }).filter { $0.localizedStandardContains(query) }
    }
}

protocol ActivityBoxKartObservations: Sendable {
    func kartStatistics(for period: TimingPeriod, on track: RaceTrack) async -> [ActivityBoxObservedKart]
}

struct ActivityBoxProfileFields: Encodable, Equatable, Sendable {
    var firstName: String
    var name: String
    var alias: String

    init(_ profile: ActivityBoxProfile) {
        firstName = profile.firstName ?? ""
        name = profile.name ?? ""
        alias = profile.alias ?? ""
    }

    var trimmed: Self {
        var result = self
        result.firstName = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        result.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        result.alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }
}

enum ActivityBoxProfileChange: Sendable {
    case fields(ActivityBoxProfileFields)
    case photo(Data)
}

protocol ActivityBoxAccounts: Sendable {
    func updateProfile(_ change: ActivityBoxProfileChange, owner: String, on track: RaceTrack) async throws
    func orders(on track: RaceTrack) async throws -> [ClubOrder]
    func receipt(for bill: ClubOrder.Bill, on track: RaceTrack) async throws -> Data
    func membershipStatus(on track: RaceTrack) async throws -> ClubMembershipStatus
    func raceCards(for raceID: String, on track: RaceTrack) async throws -> RaceCards
    func schedule(on track: RaceTrack) async throws -> ClubDashboardItem.Schedule?
    func messages(on track: RaceTrack) async throws -> [ClubMessage]
    func hasSavedSession(on track: RaceTrack) async throws -> Bool
    func suggestedSignInEmail(for track: RaceTrack) async -> String?
    func savedSignInCode(for email: String, on track: RaceTrack) async -> String?
    func forgetSignInCode(for email: String, on track: RaceTrack) async throws
    func needsSignInEmail(on track: RaceTrack) async throws -> Bool
    func rememberSignInEmail(_ email: String, on track: RaceTrack) async throws
    func requestCode(email: String, device: ActivityBoxDeviceKind, on track: RaceTrack) async throws
    func confirm(code: String, on track: RaceTrack, remember: Bool) async throws
    func signIn(scannedQR: String, device: ActivityBoxDeviceKind, on track: RaceTrack, remember: Bool) async throws
    func signIn(withSavedCode code: String, email: String, device: ActivityBoxDeviceKind, on track: RaceTrack, remember: Bool) async throws
    func cachedAccount(on track: RaceTrack) async throws -> ActivityBoxAccount?
    func account(on track: RaceTrack) async throws -> ActivityBoxAccount?
    func raceLicenseDebugReport(on track: RaceTrack) async -> String
    func recentRaces(on track: RaceTrack) async throws -> [ActivityBoxRaceSummary]?
    func personalProtocols(on track: RaceTrack, limit: Int?) async throws -> [ActivityBoxProtocolEntry]?
    func enrichedProtocol(_ entry: ActivityBoxProtocolEntry, on track: RaceTrack) async throws -> ActivityBoxProtocolEntry?
    func indexRankings(on track: RaceTrack, plan: PilotIndexPlan) async throws -> [ActivityBoxPilotRanking]?
    func pilotRankings(on track: RaceTrack, period: TimingPeriod?) async throws -> [ActivityBoxPilotRanking]?
    func publishedPilotRecords(on track: RaceTrack, during windows: [ClosedRange<Date>], raceID: String?) async throws -> [ActivityBoxPilotRanking]
    func racePortraits(on track: RaceTrack, startedAt: Date) async -> ActivityBoxRacePortraits?
    func pilotDirectory(on track: RaceTrack) async throws -> ActivityBoxPilotDirectory?
    func racingPortrait(personID: String, on track: RaceTrack) async -> Data?
    func race(_ summary: ActivityBoxRaceSummary, on track: RaceTrack) async throws -> HeatDetails
    func signOut(on track: RaceTrack) async throws
    func probePilotProfile(in race: ActivityBoxRaceSummary, on track: RaceTrack, result: DriverResult,
                           observedRaces: [ActivityBoxObservedRace], archive: any RaceArchive) async throws -> String
}

extension ActivityBoxAccounts {
    func personalProtocols(on track: RaceTrack) async throws -> [ActivityBoxProtocolEntry]? {
        try await personalProtocols(on: track, limit: nil)
    }
}
