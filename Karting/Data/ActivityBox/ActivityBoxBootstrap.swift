import Foundation
import KartingCore

extension ActivityBoxCall {
    func urlRequest(timeout: TimeInterval = 15) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }
}

struct ActivityBoxBootstrap: Sendable {
    let http: any HTTPTransport

    func start(on track: RaceTrack, device: ActivityBoxDeviceKind) async throws -> ActivityBoxSession {
        let session = try await guestRoutes(on: track)
        let request = try session.deviceCall(device, platform: .apple).urlRequest()
        let data = try await http.data(for: request, retry: false)
        return try session.registering(device: device, response: data)
    }

    func guestRoutes(on track: RaceTrack) async throws -> ActivityBoxSession {
        let venue = try Self.venue(for: track)
        let data = try await http.data(for: venue.connectionCall().urlRequest(), retry: false)
        return try await loadRoutes(venue.connection(from: data))
    }

    func refreshRoutes(for session: ActivityBoxSession) async throws -> ActivityBoxSession {
        let connection = try ActivityBoxConnection(host: session.host, venue: session.venue, accessToken: session.accessToken)
        return try await loadRoutes(connection, refreshing: session)
    }

    private func loadRoutes(_ connection: ActivityBoxConnection, refreshing session: ActivityBoxSession? = nil) async throws -> ActivityBoxSession {
        let data = try await http.data(for: connection.catalogueCall().urlRequest(), retry: true)
        return try connection.session(catalogue: data, additionalRoutes: Self.additionalRoutes, refreshing: session)
    }

    private static let additionalRoutes: Set<String> = ActivityBoxProfileProbe.experimentalRoutes.union([
        "person.hasPerson", "person.picture", "person.setProfile", "person.setPicture",
        "orders.listV2", "orders.downloadReceipt", "person.hasValidMembershipsV2",
        "activity-history.activity-results", "dashboard.dataV7", "inbox.messages", "ranking.settingsV2", "ranking.recordsV2"
    ])

    static func venueID(for track: RaceTrack) throws -> String {
        try venue(for: track).venue
    }

    private static func venue(for track: RaceTrack) throws -> ActivityBoxVenue {
        guard track.usesActivityBox, let resource = Bundle.main.url(forResource: "ActivityBoxVenues", withExtension: "json"),
              let venue = try JSONDecoder().decode([String: ActivityBoxVenue].self, from: Data(contentsOf: resource))[track.rawValue] else {
            throw ActivityBoxAccountError.unavailable
        }
        return venue
    }
}
