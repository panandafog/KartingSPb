import KartingCore
import Foundation

struct RaceCards: Decodable, Sendable {
    let text: String?
    let images: [Data]?
}

struct ClubDashboardItem: Decodable, Sendable {
    struct Schedule: Decodable, Sendable {
        struct Day: Decodable, Sendable {
            let day: String
            let value: String?
            let isCurrent: Bool?
        }
        let closed: String?
        let days: [Day]
    }

    let schedule: Schedule?

    private enum CodingKeys: CodingKey { case kind, data }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try values.decodeIfPresent(Int.self, forKey: .kind)
        schedule = kind == 3 ? try values.decodeIfPresent(Schedule.self, forKey: .data) : nil
    }
}

struct ClubMessage: Decodable, Sendable {
    let title: String?
    let date: String?
    let text: String?
    let isRead: Bool?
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

struct ClubMembershipStatus: Decodable, Sendable {
    let hasMembership: Bool
}

extension PersonalRaceStats {
    static func winners(in races: [ActivityBoxRaceSummary]) -> [ActivityBoxDirectoryPilot] {
        ActivityBoxPilotDirectory(rankings: nil, otherRecords: nil, races: races).pilots.sorted {
            if $0.victories.count != $1.victories.count { return $0.victories.count > $1.victories.count }
            return $0.id < $1.id
        }
    }
}
