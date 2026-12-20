import Foundation

enum ActivityBoxRaceParser {
    static func details(_ summary: ActivityBoxRaceSummary, results: Data, laps: Data?, includeBestLapGaps: Bool = false,
                        history: Data? = nil) throws -> HeatDetails {
        let decoder = JSONDecoder()
        let participants = try mergedParticipants(in: results, history: history, raceID: summary.id)
        let allLaps = laps.flatMap { try? decoder.decode([Lap].self, from: $0) }
        let lapsByDriver = Dictionary(grouping: allLaps ?? [], by: \.participantId)
        let usesPoints = participants.contains { ($0.totalPoints ?? 0) != 0 }
        var seen: Set<String> = []
        let unique = participants.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }.sorted {
            ($0.position ?? Int.max, $0.id) < ($1.position ?? Int.max, $1.id)
        }
        let winners = unique.filter { $0.position == 1 }
        let winner = winners.first?.displayName ?? summary.winnerName
        let winnerParticipantID: String? = if winners.count == 1, let winnerName = summary.winnerName,
                                              let alias = winners.first?.displayName,
                                              alias.trimmingCharacters(in: .whitespacesAndNewlines)
                                                .caseInsensitiveCompare(winnerName) == .orderedSame {
            winners.first?.id
        } else {
            nil
        }
        let drivers = unique.enumerated().map { index, participant in
            var result = driver(participant, id: index, laps: lapsByDriver[participant.id] ?? [], usesPoints: usesPoints)
            let winnerID = participant.id == winnerParticipantID ? summary.winnerPilotID : nil
            result.activityBoxPersonID = participant.personId?.value ?? winnerID ?? participant.supplementalID
            return result
        }
        let highlights = winner.map { [ResultFact(label: "Победитель", value: $0)] } ?? []
        return HeatDetails(title: summary.displayName, startedAt: summary.startedAt,
                           highlights: highlights, lapDataUnavailable: allLaps == nil,
                           drivers: includeBestLapGaps ? withBestLapGaps(drivers) : drivers)
    }

    static func hasParticipants(_ data: Data) -> Bool {
        (try? participants(in: data, decoder: JSONDecoder()))?.isEmpty == false
    }

    static func roster(in data: Data, history: Data? = nil, raceID: String? = nil) throws -> [ActivityBoxProtocolPilot] {
        try roster(from: mergedParticipants(in: data, history: history, raceID: raceID))
    }

    static func historyRoster(in data: Data, raceID: String) -> [ActivityBoxProtocolPilot]? {
        guard let details = try? JSONDecoder().decode(HistoryDetails.self, from: data),
              details.id == nil || details.id == raceID else { return nil }
        return roster(from: details.participants)
    }

    private static func roster(from participants: [Participant]) -> [ActivityBoxProtocolPilot] {
        participants.compactMap { participant in
            guard let name = participant.displayName else { return nil }
            return ActivityBoxProtocolPilot(
                name: name, personID: participant.personId?.value ?? participant.supplementalID,
                finish: .init(name: name, position: participant.position, bestLap: participant.bestTime)
            )
        }
    }

    // Session rows own the results. History can also list entrants who never recorded a lap.
    private static func mergedParticipants(in data: Data, history: Data?, raceID: String?) throws -> [Participant] {
        let decoder = JSONDecoder()
        var primary = try participants(in: data, decoder: decoder)
        guard let history, let raceID, let details = try? decoder.decode(HistoryDetails.self, from: history),
              details.id == nil || details.id == raceID else { return primary }
        let primaryByID = Dictionary(grouping: primary.indices, by: { primary[$0].id })
        let byID = Dictionary(grouping: details.participants, by: \.id)
        for candidate in details.participants {
            let id = candidate.id
            guard !id.isEmpty, byID[id]?.count == 1 else { continue }
            guard let indices = primaryByID[id] else {
                primary.append(candidate)
                continue
            }
            guard indices.count == 1, let index = indices.first, primary[index].personId?.value == nil,
                  let alias = primary[index].displayName, let other = candidate.displayName,
                  alias.caseInsensitiveCompare(other) == .orderedSame else { continue }
            if let position = primary[index].position, let other = candidate.position, position != other { continue }
            primary[index].supplementalID = candidate.personId?.value
        }
        return primary
    }

    struct ProbeRoster {
        var lines: [String]
        var personID: String?
        var ivID: String?
        var rowID: String?
        var controls: Set<ProbeControl> = []
    }

    struct ProbeControl: Hashable, Sendable {
        let label: String
        let rowID: String
        let personID: String
    }

    static func probeRoster(in data: Data, result: DriverResult, race: ActivityBoxRaceSummary, owner: ActivityBoxProfile?) -> ProbeRoster {
        guard let rows = probeParticipants(in: data) else { return ProbeRoster(lines: [String(localized: "состав не распознан")]) }
        let identified = rows.count(where: { $0.probePersonID != nil })
        let matches = rows.filter { row in
            guard let position = result.position, positivePosition(row.position) == position else { return false }
            return matchesName(row, result.name)
        }
        let match = matches.count == 1 ? matches.first : nil
        let personID = match?.probePersonID
        let ivID = match?.ivId?.value
        let summary = String(localized: "ID в составе: \(identified)/\(rows.count), строк с таким ником и местом: \(matches.count)")
        let rowsWithIVID = rows.count(where: { $0.ivId?.value != nil })
        let personIDStatus = personID == nil ? String(localized: "нет") : String(localized: "есть")
        let ivIDStatus = ivID == nil ? String(localized: "нет") : String(localized: "есть")
        let identities = String(localized: "personId участника: \(personIDStatus), ivId участника: \(ivIDStatus)")
        let winner = verifiedWinner(in: rows, race: race)
        var lines = ["\(summary), \(identities)", String(localized: "ivId в составе: \(rowsWithIVID)/\(rows.count)")]
        var controls: Set<ProbeControl> = []
        if let winner, let knownID = race.winnerPilotID {
            lines.append(compareIVID(winner, with: knownID, label: String(localized: "Победитель")))
            controls.insert(ProbeControl(label: String(localized: "Победитель"), rowID: winner.id, personID: knownID))
        }
        if let owner, let personal = personalRow(in: rows, race: race, owner: owner) {
            lines.append(compareIVID(personal, with: owner.personId, label: String(localized: "Ваш аккаунт")))
            controls.insert(ProbeControl(label: String(localized: "Ваш аккаунт"), rowID: personal.id, personID: owner.personId))
        }
        if let ivID, rows.count(where: { $0.ivId?.value == ivID }) > 1 {
            lines.append(String(localized: "ivId участника повторяется у нескольких строк в этом заезде."))
        }
        let rowID = match.flatMap { $0.id.isEmpty ? nil : $0.id }
        let uniqueIVID = ivID.flatMap { id in rows.count(where: { $0.ivId?.value == id }) == 1 ? id : nil }
        return ProbeRoster(lines: lines, personID: personID, ivID: uniqueIVID, rowID: rowID, controls: controls)
    }

    struct RelatedProbe {
        let sameIVID: Bool
        let personIDs: Set<String>
    }

    static func probeRelatedRoster(in data: Data, name: String, ivID: String, race: ActivityBoxRaceSummary) -> RelatedProbe? {
        guard let rows = probeParticipants(in: data) else { return nil }
        let names = rows.filter { matchesName($0, name) }
        guard names.count == 1, let match = names.first else { return nil }
        guard match.ivId?.value == ivID, rows.count(where: { $0.ivId?.value == ivID }) == 1 else {
            return RelatedProbe(sameIVID: false, personIDs: [])
        }
        let isWinner = match.position == 1 && verifiedWinner(in: rows, race: race)?.id == match.id
        let winnerID = isWinner ? race.winnerPilotID : nil
        return RelatedProbe(sameIVID: true, personIDs: Set([match.probePersonID, winnerID].compactMap { $0 }))
    }

    private static func probeParticipants(in data: Data) -> [Participant]? {
        let decoder = JSONDecoder()
        if let rows = try? participants(in: data, decoder: decoder) { return rows }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        for key in ["drivers", "results", "items", "data"] {
            if let roster = object[key] as? [[String: Any]],
               let encoded = try? JSONSerialization.data(withJSONObject: roster),
               let rows = try? decoder.decode([Participant].self, from: encoded) { return rows }
        }
        return nil
    }

    private static func verifiedWinner(in rows: [Participant], race: ActivityBoxRaceSummary) -> Participant? {
        let winners = rows.filter { $0.position == 1 }
        guard let name = race.winnerName, winners.count == 1, let winner = winners.first, matchesName(winner, name) else { return nil }
        return winner
    }

    private static func personalRow(in rows: [Participant], race: ActivityBoxRaceSummary, owner: ActivityBoxProfile) -> Participant? {
        guard let position = race.finishPosition, position > 0 else { return nil }
        let placed = rows.filter { $0.position == position }
        guard placed.count == 1, let row = placed.first else { return nil }
        let names = [owner.alias, owner.displayName].compactMap { $0 }
        let exactTime = race.personalBestLap.map { $0 == row.bestTime } == true
        return names.contains { matchesName(row, $0) } || exactTime ? row : nil
    }

    private static func matchesName(_ row: Participant, _ name: String) -> Bool {
        row.displayName?.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    private static func compareIVID(_ row: Participant, with personID: String, label: String) -> String {
        guard let ivID = row.ivId?.value else { return String(localized: "\(label) · ivId отсутствует") }
        return "\(label) · ivId \(ivID == personID ? String(localized: "совпадает с personId") : String(localized: "отличается от personId"))"
    }

    private static func participants(in data: Data, decoder: JSONDecoder) throws -> [Participant] {
        if let results = try? decoder.decode([Participant].self, from: data) { return results }
        return try decoder.decode(HistoryDetails.self, from: data).participants
    }

    private static func withBestLapGaps(_ drivers: [DriverResult]) -> [DriverResult] {
        guard let fastest = drivers.compactMap({ ArchiveTime.milliseconds($0.bestLap) }).min() else { return drivers }
        return drivers.map { driver in
            guard let time = ArchiveTime.milliseconds(driver.bestLap), time > fastest else { return driver }
            var result = driver
            result.facts.append(ResultFact(label: "До лучшего круга заезда", value: "+\(ArchiveTime.formatted(time - fastest))"))
            return result
        }
    }

    private static func driver(_ participant: Participant, id: Int, laps: [Lap], usesPoints: Bool) -> DriverResult {
        let ordered = laps.sorted { $0.lapNumber < $1.lapNumber }
        let valid = ordered.filter(\.isTimed)
        let best = valid.min { $0.time < $1.time }
        let bestTime = best?.time ?? participant.bestTime
        let kartLaps = valid.isEmpty ? ordered : valid
        let karts = Set(kartLaps.compactMap { ActivityBoxKartRecord.kartNumber($0.kartNumber) })
        let bestLapKarts = Set(valid.filter { $0.time == bestTime }.compactMap { ActivityBoxKartRecord.kartNumber($0.kartNumber) })
        var result = DriverResult(id: id, position: positivePosition(participant.position),
                                  name: participant.displayName ?? "Без имени", kart: karts.count == 1 ? karts.first : nil,
                                  laps: valid.isEmpty ? nil : valid.count, bestLap: bestTime.map(ArchiveTime.formatted))
        result.bestLapNumber = best?.lapNumber
        result.bestLapKart = bestLapKarts.count == 1 ? bestLapKarts.first : nil
        result.facts = facts(for: participant, validLaps: valid, usesPoints: usesPoints)
        result.lapResults = ordered.enumerated().map { index, lap in
            LapResult(id: index, number: lap.lapNumber >= 0 ? lap.lapNumber : nil,
                      time: lap.time > 0 ? lap.time : nil, position: positivePosition(lap.position),
                      recordedAt: ActivityBoxDate.parse(lap.startTime), labels: lap.labels,
                      isPaceLap: lap.isTimed, countsForRace: lap.isTimed)
        }
        return result
    }

    private static func facts(for participant: Participant, validLaps: [Lap], usesPoints: Bool) -> [ResultFact] {
        var facts: [ResultFact] = []
        if usesPoints, let points = participant.totalPoints {
            facts.append(ResultFact(label: "Очки", value: String(points)))
        }
        if validLaps.count > 1 {
            let times = validLaps.map(\.time)
            let average = times.reduce(0.0) { $0 + Double($1) } / Double(times.count)
            if let time = Int(exactly: average.rounded()) {
                facts.append(ResultFact(label: "Средний круг", value: ArchiveTime.formatted(time)))
            }
            if let slowest = times.max() {
                facts.append(ResultFact(label: "Самый медленный круг", value: ArchiveTime.formatted(slowest)))
            }
        }
        return facts
    }

    private static func positivePosition(_ position: Int?) -> String? {
        position.flatMap { $0 > 0 ? String($0) : nil }
    }

    private struct Participant: Decodable {
        private enum CodingKeys: String, CodingKey {
            case id, personId, ivId, personID, PersonId, alias, name, position, totalPoints, scoreDefault, score
        }

        var supplementalID: String?
        let id: String
        let personId: ActivityBoxPilotIdentity.PersonID?
        let ivId: ActivityBoxPilotIdentity.PersonID?
        let personID: ActivityBoxPilotIdentity.PersonID?
        let PersonId: ActivityBoxPilotIdentity.PersonID?

        var probePersonID: String? { personId?.value ?? personID?.value ?? PersonId?.value }
        let alias: String?
        let name: String?
        let position: Int?
        let totalPoints: Int?
        let scoreDefault: Int?
        let score: String?

        var displayName: String? {
            [alias, name].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty && $0 != "-" && $0 != "—" }
        }

        var bestTime: Int? {
            guard let time = ArchiveTime.milliseconds(score), time == scoreDefault else { return nil }
            return time
        }
    }

    private struct HistoryDetails: Decodable {
        let id: String?
        let participants: [Participant]
    }

    private struct Lap: Decodable {
        let participantId: String
        let lapNumber: Int
        let time: Int
        let position: Int?
        let kartNumber: String?
        let points: Int?
        let startTime: String?

        var isTimed: Bool { lapNumber > 0 && time > 0 }

        var labels: [String] {
            [kartNumber.map { String(localized: "Карт №\($0)") },
             points.flatMap { $0 == 0 ? nil : String(localized: "Очки: \($0)") }].compactMap { $0 }
        }

        enum CodingKeys: String, CodingKey {
            case participantId, lapNumber, position, kartNumber, points, startTime
            case time = "LapTimeMs"
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            participantId = try values.decode(String.self, forKey: .participantId)
            lapNumber = try values.decode(Int.self, forKey: .lapNumber)
            time = try values.decodeIfPresent(Int.self, forKey: .time) ?? 0
            position = try values.decodeIfPresent(Int.self, forKey: .position)
            points = try values.decodeIfPresent(Int.self, forKey: .points)
            startTime = try values.decodeIfPresent(String.self, forKey: .startTime)
            kartNumber = (try? values.decode(String.self, forKey: .kartNumber)) ??
                (try? values.decode(Int.self, forKey: .kartNumber)).map(String.init)
        }
    }
}
