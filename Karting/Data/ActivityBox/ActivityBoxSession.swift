import KartingCore
import CryptoKit
import Foundation

extension ActivityBoxAccountClient {
    static func rankingDateParameters(_ dates: ClosedRange<Date>) -> [URLQueryItem] {
        RankingSettings.dateParameters(dates)
    }
}

extension ActivityBoxSession {
    var profileCacheKey: Data? {
        guard let deviceToken else { return nil }
        let context = "\(venue)\u{0}\(deviceToken)\u{0}\(authorizationID?.uuidString ?? "")"
        return Data(SHA256.hash(data: Data(context.utf8)))
    }

    func request(_ action: String, method: String, query: [URLQueryItem] = [], body: Data? = nil,
                 accept: String = "application/json", timeout: TimeInterval = 15) throws -> URLRequest {
        try call(action, method: method, query: query, body: body, accept: accept).urlRequest(timeout: timeout)
    }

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
