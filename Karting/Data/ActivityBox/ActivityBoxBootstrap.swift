import Foundation

struct ActivityBoxBootstrap: Sendable {
    let http: any HTTPTransport

    func start(on track: RaceTrack, device: ActivityBoxDeviceKind) async throws -> ActivityBoxSession {
        var session = try await guestRoutes(on: track)
        let request = try session.request("device.token", method: "GET", query: [
            URLQueryItem(name: "os", value: "1"), URLQueryItem(name: "kind", value: String(device.rawValue)),
            URLQueryItem(name: "locale", value: "ru"), URLQueryItem(name: "userAgent", value: "Karting SPb / iOS")
        ])
        let data = try await http.data(for: request, retry: false)
        let token = try JSONDecoder().decode(String.self, from: data)
        guard ActivityBoxSession.validHeader(token) else { throw ActivityBoxAccountError.unavailable }
        session.deviceToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        session.deviceKind = device
        return session
    }

    func guestRoutes(on track: RaceTrack) async throws -> ActivityBoxSession {
        let venue = try Self.venue(for: track)
        let guest = try await guestSession(venue: venue)
        return try await loadRoutes(host: guest.host, venue: guest.venue, accessToken: guest.accessToken)
    }

    func refreshRoutes(for session: ActivityBoxSession) async throws -> ActivityBoxSession {
        var updated = try await loadRoutes(host: session.host, venue: session.venue, accessToken: session.accessToken)
        updated.deviceToken = session.deviceToken
        updated.authorizationID = session.authorizationID
        updated.signInAddress = session.signInAddress
        updated.scannedCode = session.scannedCode
        updated.raceLicenseTag = session.raceLicenseTag
        updated.deviceKind = session.deviceKind
        updated.tokenGeneration = session.tokenGeneration
        return updated
    }

    private func guestSession(venue: Venue) async throws -> Guest {
        var target = URLComponents()
        target.scheme = "https"
        target.host = venue.server
        target.path = "/api/connectioninfo/encrypted"
        target.queryItems = [URLQueryItem(name: "message", value: venue.message),
                             URLQueryItem(name: "locationType", value: "3"), URLQueryItem(name: "type", value: "mobile")]
        target.percentEncodedQuery = target.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = target.url else { throw ActivityBoxAccountError.unavailable }
        let data = try await http.data(for: Self.jsonRequest(url), retry: false)
        let guest = try JSONDecoder().decode(Guest.self, from: data)
        guard guest.venue == venue.venue, ActivityBoxSession.validHost(guest.host),
              ActivityBoxSession.validHeader(guest.accessToken) else { throw ActivityBoxAccountError.unavailable }
        return guest
    }

    private func loadRoutes(host: String, venue: String, accessToken: String) async throws -> ActivityBoxSession {
        guard ActivityBoxSession.validHost(host), venue.range(of: #"\A[a-z0-9]+\z"#, options: .regularExpression) != nil,
              ActivityBoxSession.validHeader(accessToken),
              let url = URL(string: "https://\(host)/api/features/version/\(venue)") else {
            throw ActivityBoxAccountError.unavailable
        }
        let token = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = Self.jsonRequest(url)
        request.setValue(token, forHTTPHeaderField: "X-Fast-AccessToken")
        let data = try await http.data(for: request, retry: true)
        let catalogue = try JSONDecoder().decode(Catalogue.self, from: data)
        guard ActivityBoxSession.validHeader(catalogue.version) else { throw ActivityBoxAccountError.unavailable }
        let routes = catalogue.features.reduce(into: [String: ActivityBoxSession.Route]()) { routes, feature in
            for action in feature.actions ?? [] {
                guard let name = action.name, let method = action.method, let url = action.url else { continue }
                let key = "\(feature.name).\(name)"
                if Self.usedRoutes.contains(key) { routes[key] = .init(method: method, url: url) }
            }
        }
        return ActivityBoxSession(host: host, venue: venue, accessToken: token,
                                  version: catalogue.version.trimmingCharacters(in: .whitespacesAndNewlines), routes: routes)
    }

    private static let usedRoutes: Set<String> = {
        var routes: Set<String> = ["device.token", "login.basicLogin", "person.profileV2", "person.profile", "person.hasPerson",
                                   "person.picture", "person.setProfile", "person.setPicture",
                                   "orders.listV2", "orders.downloadReceipt", "person.hasValidMembershipsV2",
                                   "activity-history.activity-results", "dashboard.dataV7", "inbox.messages",
                                   "activity-history.list", "activity-history.details", "racestatistics.session",
                                   "racestatistics.laps", "livetiming.settings", "ranking.settingsV2", "ranking.recordsV2"]
        routes.formUnion(ActivityBoxProfileProbe.experimentalRoutes)
        return routes
    }()

    static func venueID(for track: RaceTrack) throws -> String {
        try venue(for: track).venue
    }

    private static func venue(for track: RaceTrack) throws -> Venue {
        guard let resource = Bundle.main.url(forResource: "ActivityBoxVenues", withExtension: "json"),
              let venue = try JSONDecoder().decode([String: Venue].self, from: Data(contentsOf: resource))[track.rawValue],
              ["backend-ru.sms-timing.com", "backend.sms-timing.com"].contains(venue.server),
              venue.venue.range(of: #"\A[a-z0-9]+\z"#, options: .regularExpression) != nil else {
            throw ActivityBoxAccountError.unavailable
        }
        return venue
    }

    private static func jsonRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private struct Venue: Decodable {
        let venue: String
        let server: String
        let message: String
    }

    private struct Guest: Decodable {
        let venue: String
        let host: String
        let accessToken: String

        enum CodingKeys: String, CodingKey {
            case venue = "ClientKey"
            case host = "ServiceAddress"
            case accessToken = "AccessToken"
        }
    }

    private struct Catalogue: Decodable {
        struct Feature: Decodable {
            struct Action: Decodable {
                let name: String?
                let method: String?
                let url: String?
            }

            let name: String
            let actions: [Action]?
        }

        let version: String
        let features: [Feature]
    }
}
