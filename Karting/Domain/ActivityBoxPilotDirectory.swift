import Foundation

enum ActivityBoxPilotIdentity {
    static func id(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.allSatisfy({ $0 == "0" || $0 == "-" }) else { return nil }
        return UUID(uuidString: value)?.uuidString.lowercased() ?? value
    }

    struct PersonID: Decodable, Hashable, Sendable {
        let value: String?

        init(from decoder: any Decoder) throws {
            let field = try decoder.singleValueContainer()
            let raw = (try? field.decode(String.self)) ?? (try? field.decode(UInt64.self)).map(String.init)
            value = ActivityBoxPilotIdentity.id(raw)
        }
    }
}

struct ActivityBoxFavoritePilot: Codable, Identifiable, Sendable {
    let track: RaceTrack
    let id: String
    let name: String
}

struct PilotIdentity: Identifiable {
    let archive: Pilot?
    let activityBox: ActivityBoxFavoritePilot?

    var id: String {
        if let archive { return "archive:\(archive.reference.track.rawValue):\(archive.reference.id)" }
        return "activity-box:\(activityBox?.track.rawValue ?? ""):\(activityBox?.id ?? "")"
    }

    var name: String { activityBox?.name ?? archive?.displayName ?? String(localized: "Пилот") }

    func matches(_ text: String) -> Bool {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || name.localizedStandardContains(query)
            || archive?.displayName.localizedStandardContains(query) == true
            || archive?.nickname?.localizedStandardContains(query) == true
            || archive?.reference.id.description == query || activityBox?.id == query
    }
}

struct PilotLink: Codable {
    let archive: Pilot
    let activityBox: ActivityBoxFavoritePilot
}

struct ActivityBoxDirectoryPilot: Identifiable, Sendable {
    let id: String
    let name: String
    let otherNames: [String]
    let bestLap: Int?
    let lastSeen: Date?
    let lapTimes: [ResultFact]
    let victories: [ActivityBoxRaceSummary]
    let portraitRecord: ActivityBoxPilotRanking?

    var dataSources: [DataSource] {
        var sources: [DataSource] = []
        if portraitRecord != nil { sources.append(.activityBoxRanking) }
        if !victories.isEmpty { sources.append(.activityBoxHistory) }
        return sources
    }

    func matches(_ text: String, includesID: Bool) -> Bool {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || name.localizedStandardContains(query)
            || otherNames.contains { $0.localizedStandardContains(query) }
            || (includesID && id.caseInsensitiveCompare(query) == .orderedSame)
    }
}

struct ActivityBoxPilotDirectory: Sendable {
    let pilots: [ActivityBoxDirectoryPilot]
    let unidentifiedRecords: [ActivityBoxPilotRanking]
    let hasMissingSources: Bool
    let dataSources: [DataSource]

    init(rankings: ActivityBoxPilotSearchRecords?, otherRecords: [ActivityBoxPilotRanking]?, races: [ActivityBoxRaceSummary]?) {
        let published = rankings?.publishedRecords ?? []
        let timed = Self.recordsByPilot(published)
        let additional = Self.recordsByPilot(otherRecords ?? [])
        let victories = Self.victoriesByPilot(races ?? [])
        let ids = Set(timed.keys).union(additional.keys).union(victories.keys)
        pilots = ids.compactMap { id in
            let speedRecords = timed[id] ?? []
            let records = speedRecords + (additional[id] ?? [])
            let wins = victories[id] ?? []
            let names = Self.names(records: records, wins: wins)
            guard let name = names.first else { return nil }
            let recorded = records.compactMap(\.recordedAt) + wins.compactMap(\.startedAt)
            return ActivityBoxDirectoryPilot(id: id, name: name, otherNames: Array(names.dropFirst()),
                                             bestLap: speedRecords.compactMap(\.lapTime).min(), lastSeen: recorded.max(),
                                             lapTimes: rankings?.lapTimes(for: id) ?? [], victories: wins, portraitRecord: records.first)
        }.sorted { left, right in
            let comparison = left.name.localizedStandardCompare(right.name)
            return comparison == .orderedSame ? left.id < right.id : comparison == .orderedAscending
        }
        var seen: Set<ActivityBoxPilotRanking> = []
        unidentifiedRecords = published.filter { $0.pilotID == nil && $0.participant?.isEmpty == false && seen.insert($0).inserted }
        hasMissingSources = rankings?.hasMissingWindows != false || otherRecords == nil || races == nil
        dataSources = (timed.isEmpty && additional.isEmpty && unidentifiedRecords.isEmpty ? [] : [.activityBoxRanking])
            + (victories.isEmpty ? [] : [.activityBoxHistory])
    }

    func matching(_ text: String, includesID: Bool = true) -> [ActivityBoxDirectoryPilot] {
        pilots.filter { $0.matches(text, includesID: includesID) }
    }

    func unidentifiedMatching(_ text: String) -> [ActivityBoxPilotRanking] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? unidentifiedRecords : unidentifiedRecords.filter { $0.displayName.localizedStandardContains(query) }
    }

    private static func victoriesByPilot(_ races: [ActivityBoxRaceSummary]) -> [String: [ActivityBoxRaceSummary]] {
        var grouped: [String: [ActivityBoxRaceSummary]] = [:]
        for race in races {
            if race.winnerName != nil, let id = race.winnerPilotID { grouped[id, default: []].append(race) }
        }
        return grouped
    }

    private static func recordsByPilot(_ records: [ActivityBoxPilotRanking]) -> [String: [ActivityBoxPilotRanking]] {
        var grouped: [String: [ActivityBoxPilotRanking]] = [:]
        for record in records {
            if let id = record.pilotID { grouped[id, default: []].append(record) }
        }
        return grouped
    }

    private static func names(records: [ActivityBoxPilotRanking], wins: [ActivityBoxRaceSummary]) -> [String] {
        let candidates = records.map { ($0.participant, $0.recordedAt) } + wins.map { ($0.winnerName, $0.startedAt) }
        let ordered = candidates.sorted { ($0.1 ?? .distantPast) > ($1.1 ?? .distantPast) }
        var seen: Set<String> = []
        return ordered.compactMap { name, _ in
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name != "-",
                  seen.insert(name.lowercased()).inserted else { return nil }
            return name
        }
    }
}

struct ActivityBoxProtocolPilotMatch: Identifiable {
    static let recentProtocolLimit = 24

    let id: String
    let name: String
    let races: [ActivityBoxRaceSummary]

    static func find(_ query: String, in protocols: [ActivityBoxProtocolEntry]) -> [Self] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var names: [String: String] = [:]
        var races: [String: [ActivityBoxRaceSummary]] = [:]
        var matches: Set<String> = []
        for entry in protocols {
            var seen: Set<String> = []
            for pilot in entry.roster ?? [] {
                guard let id = pilot.personID else { continue }
                if pilot.name.localizedStandardContains(query) || id.caseInsensitiveCompare(query) == .orderedSame {
                    matches.insert(id)
                }
                guard seen.insert(id).inserted else { continue }
                if names[id] == nil { names[id] = pilot.name }
                races[id, default: []].append(entry.race)
            }
        }
        return matches.compactMap { id in
            guard let name = names[id], let appearances = races[id] else { return nil }
            return Self(id: id, name: name, races: appearances)
        }.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    static func unidentified(_ query: String, in protocols: [ActivityBoxProtocolEntry]) -> [ActivityBoxProtocolEntry] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return protocols.filter { entry in
            entry.roster?.contains { $0.personID == nil && $0.name.localizedStandardContains(query) } == true
        }
    }
}
