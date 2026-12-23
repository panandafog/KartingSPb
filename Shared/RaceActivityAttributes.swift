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
        var updatedAt = Date.now
        var disconnected: Bool?

        enum Status { case live, stale, disconnected, finished }

        func status(stale: Bool) -> Status {
            if finished { return .finished }
            if disconnected == true { return .disconnected }
            return stale ? .stale : .live
        }

        var staleDate: Date? { finished ? nil : updatedAt.addingTimeInterval(90) }
        var dismissalDate: Date { updatedAt.addingTimeInterval(300) }
    }
}
