import ActivityKit
import Foundation

struct RaceActivityAttributes: ActivityAttributes {
    let club: String
    let track: String
    let race: String

    var liveURL: URL? { URL(string: "kartingspb://live/" + track) }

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
        var disconnected: Bool?
        var outdated: Bool?

        enum Status { case live, waiting, stale, disconnected, finished }

        func status(stale: Bool) -> Status {
            if finished { return .finished }
            if disconnected == true { return .disconnected }
            if stale || outdated == true { return .stale }
            return waiting == true ? .waiting : .live
        }

        var staleDate: Date? { finished ? nil : updatedAt.addingTimeInterval(90) }
        var dismissalDate: Date { updatedAt.addingTimeInterval(300) }
    }
}
