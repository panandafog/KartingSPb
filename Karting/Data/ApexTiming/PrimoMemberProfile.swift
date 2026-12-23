import KartingCore
import Foundation

extension PrimoBestTimesClient {
    func memberProfile(account: Account, linkedMemberID: String? = nil) async throws -> (PrimoMemberProfile, PrimoCookies) {
        let memberID = linkedMemberID ?? account.ranking.memberID
        let result = try await request(PrimoCabinet.memberURL(memberID, own: linkedMemberID == nil), cookies: account.cookies)
        let profile = try Self.decode {
            try PrimoCabinet.parseMemberProfile(result.text, memberID: memberID, own: linkedMemberID == nil)
        }
        return (profile, result.cookies)
    }

    func memberCard(account: Account) async throws -> (PrimoMemberCard, PrimoCookies) {
        let url = PrimoCabinet.dashboard
        let result = try await request(url, cookies: account.cookies)
        return (PrimoCabinet.parseMemberCard(result.text), result.cookies)
    }

    func memberHistory(account: Account, start: Int, count: Int) async throws -> (PrimoPersonalRacePage, PrimoCookies) {
        let memberID = account.ranking.memberID
        let form = ["center_id": Self.center, "type": "member_results", "member_id": memberID, "start": String(start), "count": String(count)]
        let result = try await request(PrimoCabinet.profileEndpoint, cookies: account.cookies, form: form,
                                       referer: PrimoCabinet.memberURL(memberID))
        return (try Self.decode { try PrimoCabinet.parseMemberHistory(result.text) }, result.cookies)
    }

    func memberStandings(account: Account, race: PrimoPersonalRace) async throws -> ([PrimoPersonalStanding], PrimoCookies) {
        let memberID = account.ranking.memberID
        let form = ["center_id": Self.center, "type": "session_results", "session_id": race.id]
        let result = try await request(PrimoCabinet.profileEndpoint, cookies: account.cookies, form: form,
                                       referer: PrimoCabinet.memberURL(memberID))
        return (try Self.decode { try PrimoCabinet.parseMemberStandings(result.text, memberID: memberID) }, result.cookies)
    }
}

struct PrimoProgressSeries: Identifiable {
    struct Point: Identifiable {
        let id: String
        let startedAt: Date?
        let date: String?
        let race: String?
        let rank: String?
        let milliseconds: Int
    }

    var id: String { "\(trackID)/\(kartID)" }
    let trackID: String
    let trackName: String?
    let kartID: String
    let kartName: String?
    let points: [Point]
}

extension PrimoBestTimesClient {
    private static let mobileCabinet = URL(string: "https://app.primokarting.ru/gokarts/")!
    private static let mobileLogin = URL(string: "app/login.php?center=" + center, relativeTo: mobileCabinet)!.absoluteURL
    private static let mobileProgress = URL(string: "functions/request_app_member_evolution.php", relativeTo: mobileCabinet)!.absoluteURL

    func signInToMobile(using credentials: Credentials) async throws -> PrimoCookies {
        let entry = try await request(Self.mobileLogin, cookies: .init())
        let endpoint = URL(string: "functions/request_login.php", relativeTo: Self.mobileCabinet)!.absoluteURL
        let form = ["center_id": Self.center, "type": "login", "pseudo_email": credentials.login,
                    "password": credentials.password, "is_app": "true"]
        let result = try await request(endpoint, cookies: entry.cookies, form: form, referer: Self.mobileLogin)
        let reply = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard reply == "ok", !result.cookies.isEmpty else { throw PrimoAccountError.credentials }
        return result.cookies
    }

    func mobileProgress(cookies: PrimoCookies) async throws -> ([PrimoProgressSeries], PrimoCookies) {
        let response = try await request(Self.mobileProgress, cookies: cookies)
        let payload = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if payload == "not_log" { throw PrimoAccountError.expired }
        return (try Self.parseMobileProgress(payload), response.cookies)
    }

    static func progressDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        if let date = try? Date(text, strategy: .iso8601) { return date }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "T", with: " ")
        let parts = value.split(separator: " ")
        guard let day = parts.first else { return nil }
        let format = day.prefix(4).allSatisfy(\.isNumber) ? "yyyy-MM-dd" : "dd.MM.yyyy"
        let time = parts.count < 2 ? "" : (parts[1].count > 5 ? " HH:mm:ss" : " HH:mm")
        return ArchiveTime.date(value.replacingOccurrences(of: "/", with: "."), format: format + time)
    }

    static func parseMobileProgress(_ html: String) throws -> [PrimoProgressSeries] {
        let pattern = #"(?s)\bgraphic_data\s*=\s*(\{.*?\}|\[.*?\])\s*(?:;|</script\s*>)"#
        guard let raw = ArchiveHTML.firstCapture(pattern, in: html) else {
            if html.range(of: #"class=["'][^"']*\bno_results\b"#, options: .regularExpression) != nil { return [] }
            throw PrimoAccountError.format
        }
        let payload = try JSONSerialization.jsonObject(with: Data(raw.utf8))
        guard payload is [String: Any] || payload is [Any] else { throw PrimoAccountError.format }
        let tracks = mobileProgressLabels("track", in: html)
        let karts = mobileProgressLabels("kart", in: html)
        return orderedEntries(payload).flatMap { trackID, track in
            orderedEntries(track).compactMap { kartID, kart in
                var seen = Set<String>()
                let points = orderedEntries(kart).compactMap { key, item -> PrimoProgressSeries.Point? in
                    guard let row = item as? [String: Any], let time = integer(row["time_millisecond"]), time > 0 else { return nil }
                    let id = string(row["session_id"]) ?? key
                    guard seen.insert(id).inserted else { return nil }
                    let date = string(row["date"])
                    return .init(id: id, startedAt: progressDate(date), date: date, race: string(row["race_name"]),
                                 rank: string(row["rank"]), milliseconds: time)
                }
                guard !points.isEmpty else { return nil }
                return PrimoProgressSeries(trackID: trackID, trackName: tracks[trackID], kartID: kartID, kartName: karts[kartID], points: points)
            }
        }
    }

    private static func orderedEntries(_ value: Any) -> [(String, Any)] {
        if let values = value as? [Any] { return values.enumerated().map { (String($0.offset), $0.element) } }
        guard let values = value as? [String: Any] else { return [] }
        return values.sorted { $0.key.compare($1.key, options: .numeric) == .orderedAscending }.map { ($0.key, $0.value) }
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        return (value as? NSNumber)?.stringValue
    }

    private static func integer(_ value: Any?) -> Int? { string(value).flatMap(Int.init) }

    private static func mobileProgressLabels(_ field: String, in html: String) -> [String: String] {
        let pattern = #"(?is)<div\b[^>]*class=["'][^"']*\b\#(field)\b[^"']*["'][^>]*>(.*?)</ul>"#
        guard let list = ArchiveHTML.firstCapture(pattern, in: html) else { return [:] }
        return ArchiveHTML.matches(#"(?is)<li\b([^>]*)>(.*?)</li>"#, in: list).reduce(into: [:]) { labels, match in
            guard let tag = ArchiveHTML.group(1, of: match, in: list), let id = PrimoCabinet.htmlAttribute("data-id", in: tag),
                  let label = ArchiveHTML.group(2, of: match, in: list).map(ArchiveHTML.plainText), !label.isEmpty else { return }
            labels[id] = label
        }
    }
}
