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
        // Optional for activities created by an earlier build. A wait can become
        // a real heat while the phone is locked and attributes are immutable.
        var heat: String?
        var waiting: Bool?
        var driverName: String?
    }
}
