import ActivityKit
import Foundation

struct RaceActivityAttributes: ActivityAttributes {
    let club: String
    let track: String
    let race: String
    // Older activities only carry the full title.
    var shortClub: String?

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
        // Keep a resumed iPhone from announcing a heat a second time.
        var detectionAnnounced: Bool?

        enum Status { case live, waiting, stale, disconnected, finished }

        // A system expiry can belong to the previous update. A positive feed
        // warning, on the other hand, must be shown even on a recent packet.
        func status(stale: Bool, at now: Date = .now) -> Status {
            if finished { return .finished }
            if disconnected == true { return .disconnected }
            if outdated == true || (stale && !isCurrent(at: now)) { return .stale }
            return waiting == true ? .waiting : .live
        }

        private static let lifetime: TimeInterval = 90
        var staleDate: Date? { finished ? nil : updatedAt.addingTimeInterval(Self.lifetime) }
        var dismissalDate: Date { updatedAt.addingTimeInterval(300) }

        func isCurrent(at now: Date) -> Bool {
            (-5..<Self.lifetime).contains(now.timeIntervalSince(updatedAt))
        }

        var activityContent: ActivityContent<Self> {
            let priority: Double = switch status(stale: false) {
            case .live: 1
            case .waiting: 0.5
            case .stale, .disconnected, .finished: 0
            }
            return ActivityContent(state: self, staleDate: staleDate, relevanceScore: priority)
        }
    }
}
