import KartingCore
import Foundation

struct RaceCards: Decodable, Sendable {
    let text: String?
    let images: [Data]?
}

struct ClubOrder: Decodable, Sendable {
    struct Bill: Decodable, Sendable, Identifiable {
        let id: String
        let number: String?
    }

    let displayName: String?
    let orderDate: String?
    let bills: [Bill]?
    var date: Date? { ActivityBoxDate.parse(orderDate) }
}

extension PersonalRaceStats {
    static func winners(in races: [ActivityBoxRaceSummary]) -> [ActivityBoxDirectoryPilot] {
        ActivityBoxPilotDirectory(rankings: nil, otherRecords: nil, races: races).pilots.sorted {
            if $0.victories.count != $1.victories.count { return $0.victories.count > $1.victories.count }
            return $0.id < $1.id
        }
    }
}
