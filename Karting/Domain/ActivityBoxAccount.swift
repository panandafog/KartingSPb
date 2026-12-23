import Foundation

struct ActivityBoxAccount: Sendable {
    let profile: ActivityBoxProfile
    let races: [ActivityBoxRaceSummary]
    let historyUnavailable: Bool
    let raceLicenseQR: String?
    let raceLicenseSignInCode: String?
}

struct ActivityBoxProfile: Codable, Sendable {
    let personId: String
    let allowEdit: Bool?
    let alias: String?
    let firstName: String?
    let name: String?
    let bestTime: String?
    let finishedRaces: Int?
    let firstPlaces: Int?
    let secondPlaces: Int?
    let thirdPlaces: Int?
    let memberSince: String?
    let latestRace: String?
    let memberships: [ActivityBoxMembership]?

    var memberSinceDate: Date? { ActivityBoxDate.parse(memberSince) }
    var latestRaceDate: Date? { ActivityBoxDate.parse(latestRace) }

    var displayName: String {
        let givenName = firstName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let suppliedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !givenName.isEmpty && (suppliedName == givenName || suppliedName.hasPrefix("\(givenName) ")) { return suppliedName }
        let fullName = [givenName, suppliedName]
            .filter { !$0.isEmpty }.joined(separator: " ")
        if !fullName.isEmpty { return fullName }
        if let alias, !alias.isEmpty { return alias }
        return String(localized: "Профиль Activity Box")
    }
}

struct ActivityBoxMembership: Codable, Sendable {
    let name: String?
    let expires: String?

    var expiration: Date? { ActivityBoxDate.parse(expires) }
}

struct ActivityBoxRaceSummary: Decodable, Identifiable, Sendable {
    let id: String
    let name: String?
    let date: String?
    let bestTime: String?
    let bestTimeMs: String?
    let finishPosition: Int?
    let winner: String?
    let winnerPersonID: ActivityBoxPilotIdentity.PersonID?

    private enum CodingKeys: String, CodingKey {
        case id, name, date, bestTime, bestTimeMs, finishPosition, winner
        case winnerPersonID = "winnerPersonId"
    }

    var displayName: String {
        guard let name, !name.isEmpty else { return String(localized: "Заезд") }
        return name
    }

    var startedAt: Date? { ActivityBoxDate.parse(date) }

    var winnerName: String? {
        guard let winner = winner?.trimmingCharacters(in: .whitespacesAndNewlines),
              !winner.isEmpty, winner != "-" else { return nil }
        return winner
    }

    var winnerPilotID: String? { winnerPersonID?.value }

    var personalBestTime: String? { personalBestLap.map(ArchiveTime.formatted) }

    var personalBestLap: Int? {
        if let bestTimeMs, let milliseconds = Int(bestTimeMs), milliseconds > 0 {
            return milliseconds
        }
        return ArchiveTime.milliseconds(bestTime)
    }

    var personalLapTrendPoint: LapTrendPoint? {
        guard let date = startedAt, let milliseconds = personalBestLap, milliseconds > 0 else { return nil }
        return LapTrendPoint(id: id, title: displayName, date: date, milliseconds: milliseconds)
    }

    func personalDriver(in details: HeatDetails) -> Int? {
        guard let finishPosition, finishPosition > 0, let personalBestLap else { return nil }
        let matches = details.drivers.filter {
            $0.position == String(finishPosition) && ArchiveTime.milliseconds($0.bestLap) == personalBestLap
        }
        return matches.count == 1 ? matches.first?.id : nil
    }

    static func decodeList(_ data: Data) throws -> [Self] {
        var seen: Set<String> = []
        return try JSONDecoder().decode([Self].self, from: data)
            .filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
            .sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
    }
}

enum ActivityBoxDate {
    static func parse(_ date: String?) -> Date? {
        guard let date, date.count >= 10, !date.hasPrefix("0001-") else { return nil }
        if date.count == 10 { return ArchiveTime.date(date, format: "yyyy-MM-dd") }
        guard date.count >= 19 else { return nil }
        let suffix = date.dropFirst(19)
        if suffix.contains("+") || suffix.contains("-") || suffix.hasSuffix("Z") {
            return (try? Date(date, strategy: .iso8601.time(includingFractionalSeconds: true))) ??
                (try? Date(date, strategy: .iso8601))
        }
        return ArchiveTime.date(String(date.prefix(19)), format: "yyyy-MM-dd'T'HH:mm:ss")
    }
}

struct ActivityBoxPilotRanking: Decodable, Hashable, Sendable {
    let position: Int
    let participant: String?
    let profileID: ActivityBoxPilotIdentity.PersonID?
    let kart: String?
    let date: String?
    let score: String?

    private enum CodingKeys: String, CodingKey {
        case position, participant, kart, date, score
        case profileID = "personId"
    }

    var displayName: String {
        guard let participant, !participant.isEmpty else { return String(localized: "Без имени") }
        return participant
    }

    var lapTime: Int? { ArchiveTime.milliseconds(score) }
    var recordedAt: Date? { ActivityBoxDate.parse(date) }
    var personId: String? { profileID?.value }
    var pilotID: String? { profileID?.value }
}

struct ActivityBoxRacePortraits: Sendable {
    private struct LapKey: Hashable {
        let alias: String
        let bestLap: Int

        init?(name: String?, bestLap: Int?) {
            guard let alias = name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !alias.isEmpty, alias != "без имени", alias != "-", alias != "—",
                  let bestLap, bestLap > 0 else { return nil }
            self.alias = alias
            self.bestLap = bestLap
        }
    }

    private struct ResultKey: Hashable {
        let lap: LapKey
        let kart: String?
    }

    private struct Candidate: Hashable {
        let date: Date
        let kart: String?
        let id: String?
    }

    let track: RaceTrack
    let startedAt: Date
    private let matches: [ResultKey: [String?]]

    init(track: RaceTrack, startedAt: Date, records: [ActivityBoxPilotRanking], windows: [ClosedRange<Date>]? = nil,
         finishes: [PilotRaceMatch.Finish] = []) {
        self.track = track
        self.startedAt = startedAt
        let windows = windows ?? [Self.window(around: startedAt)]
        let roster = finishes.compactMap { finish -> ResultKey? in
            guard let lap = LapKey(name: finish.name, bestLap: finish.bestLap) else { return nil }
            return ResultKey(lap: lap, kart: ActivityBoxKartRecord.kartNumber(finish.kart))
        }
        var index: [ResultKey: [String?]] = [:]
        var candidates: [LapKey: Set<Candidate>] = [:]
        for record in records {
            guard let date = record.recordedAt, let lap = LapKey(name: record.participant, bestLap: record.lapTime) else { continue }
            let kart = ActivityBoxKartRecord.kartNumber(record.kart)
            let inWindow = windows.contains { $0.contains(date) }
            if inWindow, let kart {
                index[ResultKey(lap: lap, kart: kart), default: []].append(record.pilotID)
            }
            if inWindow || (-3600...1800).contains(date.timeIntervalSince(startedAt)) {
                candidates[lap, default: []].insert(Candidate(date: date, kart: kart, id: record.pilotID))
            }
        }
        Self.addCorroboratedMatches(roster: roster, candidates: candidates, to: &index)
        matches = index
    }

    // Rankings can carry the scheduled time. Require multiple independent results in that exact slot.
    private static func addCorroboratedMatches(roster: [ResultKey], candidates: [LapKey: Set<Candidate>],
                                               to index: inout [ResultKey: [String?]]) {
        var slots: [Date: [ResultKey: Candidate]] = [:]
        for (lap, results) in Dictionary(grouping: roster, by: \.lap) {
            guard results.count == 1, let result = results.first, let options = candidates[lap] else { continue }
            let compatible = options.filter { result.kart == nil || result.kart == $0.kart }
            guard compatible.count == 1, let record = compatible.first, record.kart != nil, record.id != nil else { continue }
            slots[record.date, default: [:]][result] = record
        }
        for group in slots.values {
            guard group.count >= 2, Set(group.keys.map(\.lap.alias)).count >= 2,
                  Set(group.values.map(\.kart)).count == group.count,
                  Set(group.values.map(\.id)).count == group.count else { continue }
            for (key, candidate) in group { index[key, default: []].append(candidate.id) }
        }
    }

    static func window(around start: Date) -> ClosedRange<Date> {
        start.addingTimeInterval(-60)...start.addingTimeInterval(60)
    }

    func pilot(name: String, kart: String?, bestLap: Int?) -> ActivityBoxFavoritePilot? {
        guard let lap = LapKey(name: name, bestLap: bestLap),
              let candidates = matches[ResultKey(lap: lap, kart: ActivityBoxKartRecord.kartNumber(kart))],
              let id = candidates.first ?? nil, candidates.allSatisfy({ $0 == id }) else { return nil }
        return ActivityBoxFavoritePilot(track: track, id: id, name: name)
    }
}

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

enum ActivityBoxRankingTime {
    private static let earlierOffset: TimeInterval = -3600

    static func raceWindows(start: Date, end: Date) -> [ClosedRange<Date>] {
        let window = start.addingTimeInterval(-120)...max(start, end).addingTimeInterval(120)
        return [window, earlier(window)]
    }

    static func earlier(_ window: ClosedRange<Date>) -> ClosedRange<Date> {
        window.lowerBound.addingTimeInterval(earlierOffset)...window.upperBound.addingTimeInterval(earlierOffset)
    }

    static func matches(recordedAt: Date, startedAt: Date) -> Bool {
        let offset = recordedAt.timeIntervalSince(startedAt)
        return (-60...30 * 60).contains(offset) || abs(offset - earlierOffset) <= 120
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

struct ActivityBoxKartRecord: Identifiable, Sendable {
    let id: String
    let bestLap: Int
    let recordCount: Int

    static func group(_ ranking: [ActivityBoxPilotRanking]) -> [Self] {
        let laps: [(kart: String, time: Int)] = ranking.compactMap { record in
            guard let kart = kartNumber(record.kart), let time = record.lapTime else { return nil }
            return (kart, time)
        }
        return Dictionary(grouping: laps, by: \.kart).compactMap { kart, entries in
            guard let best = entries.map(\.time).min() else { return nil }
            return Self(id: kart, bestLap: best, recordCount: entries.count)
        }.sorted { ($0.bestLap, $0.id) < ($1.bestLap, $1.id) }
    }

    static func kartNumber(_ raw: String?) -> String? {
        guard let number = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !number.isEmpty, number != "-", number != "0" else { return nil }
        return number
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

struct ActivityBoxProtocolPilot: Hashable, Sendable {
    let name: String
    let personID: String?
    var finish: PilotRaceMatch.Finish?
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

enum ActivityBoxDeviceKind: Int, Codable, Sendable {
    case phone = 1
    case tablet = 2
}
