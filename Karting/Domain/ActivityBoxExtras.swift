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

struct RacePace {
    let count: Int
    let median: Int
    let nearBest: Int
    let bestThree: Int?

    init?(_ laps: [LapResult]) {
        let times = laps.filter { $0.countsForRace && $0.isPaceLap }.compactMap(\.time).filter { $0 > 0 }.sorted()
        guard let best = times.first, times.count >= 2 else { return nil }
        count = times.count
        let lower = times[(times.count - 1) / 2]
        let upper = times[times.count / 2]
        median = lower + (upper - lower) / 2
        nearBest = times.count { $0 - best <= 500 }
        bestThree = times.count >= 3 ? Int(exactly: (times.prefix(3).reduce(0.0) { $0 + Double($1) } / 3).rounded()) : nil
    }
}

struct PersonalRaceStats {
    let positions: [Int]
    let best: Int?
    let dates: Set<String>

    init(_ races: [ActivityBoxRaceSummary]) {
        positions = races.compactMap(\.finishPosition).filter { $0 > 0 }
        best = races.compactMap(\.personalBestLap).filter { $0 > 0 }.min()
        dates = Set(races.compactMap { $0.startedAt?.formatted(ArchiveTime.archiveDate) })
    }

    var podiums: Int { positions.count { $0 <= 3 } }
    var wins: Int { positions.count { $0 == 1 } }
    var average: Double? {
        positions.isEmpty ? nil : positions.reduce(0.0) { $0 + Double($1) } / Double(positions.count)
    }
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
