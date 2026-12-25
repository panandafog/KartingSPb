import KartingCore
import Foundation

extension ActivityBoxRaceParser {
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
}
