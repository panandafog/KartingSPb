import Foundation
import KartingCore

/// A short-lived, device-only record for a cold phone launch after lock.
/// Store only a verified timing identity and the whitelisted board settings.
/// Never encode the session, login code, profile, cookies, headers or raw response.
struct WatchRaceCache: Sendable {
    static let device = WatchRaceCache(storage: ActivityBoxKeychain.watchTiming)
    static let lifetime: TimeInterval = 12 * 60 * 60
    let storage: any ActivityBoxTrackStorage

    struct Entry: Codable {
        let pilot: WatchRacePilot
        let saved: Date
        fileprivate let board: Board?
        var endpoint: ActivityBoxLiveEndpoint? { board?.endpoint }
    }

    fileprivate struct Board: Codable, Equatable {
        let host: String
        let port: Int
        let resource: String
        let venue: String

        init?(_ endpoint: ActivityBoxLiveEndpoint) {
            let prefix = "START "
            let parts = endpoint.subscription.dropFirst(prefix.count).split(separator: "@")
            guard let url = endpoint.request.url, let host = url.host, let port = url.port,
                  endpoint.subscription.hasPrefix(prefix), parts.count == 2 else { return nil }
            self.host = host
            self.port = port
            resource = String(parts[0])
            venue = String(parts[1])
        }

        // Re-run the same KartingCore validation before using anything from disk.
        var endpoint: ActivityBoxLiveEndpoint? {
            guard let data = try? JSONSerialization.data(withJSONObject: [
                "settings": ["host": host, "wssPort": port],
                "resources": [["resourceId": resource]]
            ]) else { return nil }
            return try? ActivityBoxLiveEndpoint(settings: data, venue: venue)
        }
    }

    func read(_ track: RaceTrack, at now: Date = .now) -> Entry? {
        guard let data = try? storage.load(for: track) else { return nil }
        guard let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.pilot.track == track, (-5..<Self.lifetime).contains(now.timeIntervalSince(entry.saved)),
              WatchRacePilot(track: track, id: entry.pilot.id, nickname: entry.pilot.nickname) == entry.pilot else {
            try? remove(track)
            return nil
        }
        return entry
    }

    func prepare(_ pilot: WatchRacePilot, endpoint: ActivityBoxLiveEndpoint? = nil, at now: Date = .now) {
        let previous = read(pilot.track, at: now)
        let samePilot = previous?.pilot == pilot
        let board = pilot.track.usesActivityBox ? endpoint.flatMap(Board.init) ?? (samePilot ? previous?.board : nil) : nil
        if samePilot, let previous, now.timeIntervalSince(previous.saved) < 300, board == previous.board { return }
        let entry = Entry(pilot: pilot, saved: now, board: board)
        try? storage.save(JSONEncoder().encode(entry), for: pilot.track)
    }

    func remove(_ track: RaceTrack) throws {
        try storage.remove(for: track)
    }
}
