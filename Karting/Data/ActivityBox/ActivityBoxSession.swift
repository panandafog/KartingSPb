import CryptoKit
import Foundation

extension ActivityBoxAccountClient {
    static func rankingDateParameters(_ dates: ClosedRange<Date>) -> [URLQueryItem] {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return [
            URLQueryItem(name: "startDate", value: dates.lowerBound.formatted(format)),
            URLQueryItem(name: "endDate", value: dates.upperBound.formatted(format))
        ]
    }
}

struct RankingSettings: Decodable {
    struct RaceResource: Decodable {
        let id: String
        let resourceId: ActivityBoxPilotIdentity.PersonID?
    }

    struct Resource: Decodable {
        struct ScoreGroup: Decodable { let id: String }

        let id: String
        let scoregroups: [ScoreGroup]?

        var rankingQueries: [[URLQueryItem]] {
            let base = [URLQueryItem(name: "rscId", value: id)]
            let groups = Set((scoregroups ?? []).map(\.id)).filter { !$0.isEmpty }.sorted()
            return groups.isEmpty ? [base] : groups.map { base + [URLQueryItem(name: "scgId", value: $0)] }
        }
    }

    let resources: [Resource]

    func resource(matching id: String?) -> Resource? {
        let configured = resources.filter { !$0.id.isEmpty }
        if let id { return configured.first { $0.id == id } }
        return configured.count == 1 ? configured.first : nil
    }

}

struct ActivityBoxSession: Codable, Equatable, Sendable {
    struct Route: Codable, Equatable, Sendable {
        let method: String
        let url: String
    }

    struct SignInAddress: Codable, Equatable, Sendable {
        let email: String
        let verifiedAt: Date?
    }

    let host: String
    let venue: String
    let accessToken: String
    let version: String
    let routes: [String: Route]
    var deviceToken: String?
    var authorizationID: UUID?
    var signInAddress: SignInAddress?
    var raceLicenseTag: String?
    // QR logins have no verified email. Keep their code scoped to this session only.
    var scannedCode: String?
    var deviceKind: ActivityBoxDeviceKind?
    var tokenGeneration: UUID?

    func matchesAuthorization(_ other: ActivityBoxSession) -> Bool {
        guard venue == other.venue, let deviceToken, let otherDeviceToken = other.deviceToken else { return false }
        if let authorizationID { return authorizationID == other.authorizationID }
        return other.authorizationID == nil && deviceToken == otherDeviceToken
    }

    func matchesTokens(_ other: ActivityBoxSession) -> Bool {
        deviceToken == other.deviceToken && accessToken == other.accessToken && tokenGeneration == other.tokenGeneration
    }

    var raceLicenseQR: String? {
        guard deviceToken != nil, let raceLicenseTag, Self.validRaceLicenseTag(raceLicenseTag),
              venue.range(of: #"\A[a-z0-9]+\z"#, options: .regularExpression) != nil else { return nil }
        return "https://smstim.in?[\"\(venue)\",\"\(raceLicenseTag)\"]"
    }

    static func validRaceLicenseTag(_ value: String) -> Bool {
        UUID(uuidString: value) != nil || value.range(of: #"\A[a-zA-Z0-9]{8,32}\z"#, options: .regularExpression) != nil
    }

    var profileCacheKey: Data? {
        guard let deviceToken else { return nil }
        let context = "\(venue)\u{0}\(deviceToken)\u{0}\(authorizationID?.uuidString ?? "")"
        return Data(SHA256.hash(data: Data(context.utf8)))
    }

    func request(_ action: String, method: String, query: [URLQueryItem] = [], body: Data? = nil,
                 accept: String = "application/json", timeout: TimeInterval = 15) throws -> URLRequest {
        guard Self.validHost(host), let route = routes[action], route.method == method,
              route.url.hasPrefix("api/"), route.url.hasSuffix("/{clientKey}") else { throw ActivityBoxAccountError.unavailable }

        let path = route.url.replacingOccurrences(of: "{clientKey}", with: venue)
        guard path.range(of: #"\Aapi(?:/[A-Za-z0-9_-]+)+\z"#, options: .regularExpression) != nil else {
            throw ActivityBoxAccountError.unavailable
        }
        var target = URLComponents()
        target.scheme = "https"
        target.host = host
        target.path = "/\(path)"
        if !query.isEmpty { target.queryItems = query }
        guard let url = target.url else { throw ActivityBoxAccountError.unavailable }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue(accessToken, forHTTPHeaderField: "X-Fast-AccessToken")
        request.setValue(version, forHTTPHeaderField: "X-Fast-Version")
        if let deviceToken { request.setValue(deviceToken, forHTTPHeaderField: "X-Fast-DeviceToken") }
        return request
    }

    static func validHost(_ host: String) -> Bool {
        host.range(of: #"\Amobile-api[0-9]+\.sms-timing\.com\z"#, options: .regularExpression) != nil
    }

    static func validHeader(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.utf8.count <= 512 && trimmed.utf8.allSatisfy { (32...126).contains($0) }
    }
}

enum ActivityBoxAccountError: LocalizedError {
    case unavailable
    case invalidEmail
    case invalidCode
    case codeRequired
    case signInRequired
    case busy
    case storage

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "Activity Box сейчас недоступен. Попробуйте ещё раз.")
        case .invalidEmail: String(localized: "Введите адрес почты, связанный с вашим аккаунтом Activity Box.")
        case .invalidCode: String(localized: "Код не подошёл. Сверьте его с письмом или запросите новый.")
        case .codeRequired: String(localized: "Сначала запросите код на почту.")
        case .signInRequired: String(localized: "Войдите в Activity Box заново.")
        case .busy: String(localized: "Дождитесь завершения предыдущего запроса.")
        case .storage: String(localized: "Не удалось получить доступ к защищённому хранилищу входа.")
        }
    }
}

extension ActivityBoxSession {
    func profileRequest(_ change: ActivityBoxProfileChange) throws -> URLRequest {
        switch change {
        case .fields(let fields):
            return try request("person.setProfile", method: "POST", body: JSONEncoder().encode(fields.trimmed))
        case .photo(let jpeg):
            guard jpeg.starts(with: [0xff, 0xd8, 0xff]) else { throw ActivityBoxAccountError.unavailable }
            var upload = try request("person.setPicture", method: "POST", body: jpeg, accept: "*/*", timeout: 45)
            upload.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            return upload
        }
    }
}

// Short-lived, in-memory results for repeated lookups of the same completed session.
struct HistoricalRankingCache {
    struct Key: Hashable {
        let track: RaceTrack
        let authorization: UUID
        let query: [URLQueryItem]
        let dates: ClosedRange<Date>
    }

    private var entries: [Key: (expires: Date, rows: [ActivityBoxPilotRanking])] = [:]

    func records(for key: Key, now: Date = .now) -> [ActivityBoxPilotRanking]? {
        guard let entry = entries[key], entry.expires > now else { return nil }
        return entry.rows
    }

    mutating func save(_ rows: [ActivityBoxPilotRanking], for key: Key, now: Date = .now) {
        guard key.dates.upperBound < now.addingTimeInterval(-3600), (1...64).contains(rows.count) else { return }
        entries = entries.filter { $0.value.expires > now }
        if entries.count >= 48, let oldest = entries.min(by: { $0.value.expires < $1.value.expires }) {
            entries[oldest.key] = nil
        }
        entries[key] = (now.addingTimeInterval(300), rows)
    }
}

extension ActivityBoxAccountClient {
    static func raceLicenseResponseShape(_ data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return "HTTP 2xx · non-JSON response"
        }
        guard let object = json as? [String: Any] else {
            return "HTTP 2xx · \(json is [Any] ? "array" : "scalar")"
        }
        let identifiers = ["tag", "Tag", "fallbackTag", "personTag", "qrTag", "qrCode", "raceLicense", "loginCode", "personId", "PersonId"]
        let flags = ["hasPerson", "HasPerson", "loggedIn", "LoggedIn"]
        let containers = ["data", "result", "person", "member", "profile", "account"]

        func describe(_ fields: [String: Any], at path: String, depth: Int) -> [String] {
            var parts = ["\(path.isEmpty ? "root" : String(path.dropLast())) fields: \(fields.count)"]
            for key in identifiers {
                guard let value = fields[key] else { continue }
                let kind: String
                if let string = value as? String {
                    kind = UUID(uuidString: string) != nil ? "UUID" : "string (\(string.utf8.count) bytes)"
                } else {
                    kind = value is NSNull ? "null" : "not a string"
                }
                parts.append("\(path)\(key): \(kind)")
            }
            for key in flags {
                guard let value = fields[key] else { continue }
                let state = (value as? Bool).map { $0 ? "true" : "false" } ?? "not a boolean"
                parts.append("\(path)\(key): \(state)")
            }
            if depth < 2 {
                for key in containers {
                    if let nested = fields[key] as? [String: Any] {
                        parts += describe(nested, at: path + key + ".", depth: depth + 1)
                    }
                }
            }
            return parts
        }

        return (["HTTP 2xx"] + describe(object, at: "", depth: 0)).joined(separator: " · ")
    }

    static func raceLicenseError(_ error: any Error) -> String {
        if let status = (error as? HTTPResponseError)?.status { return "HTTP \(status)" }
        if let urlError = error as? URLError { return "network error \(urlError.code.rawValue)" }
        if error is CancellationError { return "cancelled" }
        return "request unavailable (check route catalogue)"
    }
}
