import ActivityKit
import Foundation

struct RaceActivityAttributes: ActivityAttributes {
    let club: String
    let track: String
    let race: String

    struct ContentState: Codable, Hashable {
        let kart: String?
        let position: Int?
        let best: String?
        let remaining: Int?
        let laps: Int?
        let finished: Bool
        var lapInterval: ClosedRange<Date>?
        var updatedAt = Date.now
    }
}
