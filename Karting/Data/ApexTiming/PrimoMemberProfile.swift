import KartingCore
import Foundation

struct PrimoMemberProfile {
    struct Lap: Identifiable {
        var id: Int { number }
        let number: Int
        let milliseconds: Int
    }

    let nickname: String?
    let portrait: URL?
    let skill: String?
    let skillPoints: String?
    let distance: String?
    let lapCount: String?
    let sessions: String?
    let races: String?
    let lastRank: String?
    let lastBestLap: Int?
    let lastLaps: [Lap]
    let historyPageSize: Int?
}

struct PrimoMemberCard {
    let portrait: URL?
    let qrPayload: String?
}

struct PrimoPersonalRace: Identifiable, Equatable {
    let id: String
    let name: String
    let date: String?
    let track: String?
    let kart: String?
    let rank: String?
    let bestLap: String?
}

struct PrimoPersonalRacePage {
    let races: [PrimoPersonalRace]
    let nextStart: Int?
}

struct PrimoPersonalStanding {
    let rank: String?
    let name: String
    let kart: String?
    let bestLap: String?
    let isMe: Bool
    let linkedMemberID: String?
}

extension PrimoBestTimesClient {
    private static let profileEndpoint = URL(string: "functions/request_member_profile.php", relativeTo: cabinet)!.absoluteURL

    func memberProfile(account: Account, linkedMemberID: String? = nil) async throws -> (PrimoMemberProfile, PrimoCookies) {
        let memberID = linkedMemberID ?? account.ranking.memberID
        let result = try await request(Self.memberURL(memberID, own: linkedMemberID == nil), cookies: account.cookies)
        return (try Self.parseMemberProfile(result.text, memberID: memberID, own: linkedMemberID == nil), result.cookies)
    }

    func memberCard(account: Account) async throws -> (PrimoMemberCard, PrimoCookies) {
        let url = URL(string: "member_dashboard.php?center=" + Self.center, relativeTo: Self.cabinet)!.absoluteURL
        let result = try await request(url, cookies: account.cookies)
        return (Self.parseMemberCard(result.text), result.cookies)
    }

    func memberHistory(account: Account, start: Int, count: Int) async throws -> (PrimoPersonalRacePage, PrimoCookies) {
        let memberID = account.ranking.memberID
        let form = ["center_id": Self.center, "type": "member_results", "member_id": memberID, "start": String(start), "count": String(count)]
        let result = try await request(Self.profileEndpoint, cookies: account.cookies, form: form, referer: Self.memberURL(memberID))
        return (try Self.parseMemberHistory(result.text), result.cookies)
    }

    func memberStandings(account: Account, race: PrimoPersonalRace) async throws -> ([PrimoPersonalStanding], PrimoCookies) {
        let memberID = account.ranking.memberID
        let form = ["center_id": Self.center, "type": "session_results", "session_id": race.id]
        let result = try await request(Self.profileEndpoint, cookies: account.cookies, form: form, referer: Self.memberURL(memberID))
        return (try Self.parseMemberStandings(result.text, memberID: memberID), result.cookies)
    }

    private static func memberURL(_ memberID: String, own: Bool = true) -> URL {
        var parts = URLComponents(url: URL(string: "member.php", relativeTo: cabinet)!.absoluteURL, resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "center", value: center), .init(name: "member", value: memberID)]
        if own { parts.queryItems?.append(.init(name: "mode", value: "profile")) }
        return parts.url!
    }
}

extension PrimoBestTimesClient {
    static func parseMemberProfile(_ html: String, memberID: String, own: Bool = true) throws -> PrimoMemberProfile {
        guard let config = ArchiveHTML.firstCapture(#"(?s)\bvar\s+member_config\s*=\s*\{(.*?)\};"#, in: html),
              configValue("member_id", in: config) == memberID else { throw PrimoAccountError.format }
        guard !own || ArchiveHTML.firstCapture(#"(?m)^\s*own_profile\s*:\s*(true|false)"#, in: config) == "true" else {
            throw PrimoAccountError.format
        }
        let hasHistory = own && ArchiveHTML.firstCapture(#"(?m)^\s*use_members_results\s*:\s*(true|false)"#, in: config) == "true"
        let pageSize = configValue("count", in: config).flatMap(Int.init).flatMap { (1...100).contains($0) ? $0 : nil }
        if hasHistory, pageSize == nil { throw PrimoAccountError.format }

        let stats = memberSection("statistics", in: html) ?? ""
        let last = memberSection("last_race", in: html) ?? ""
        let skill = ArchiveHTML.firstCapture(#"(?is)<span\b[^>]*class="skill_name"[^>]*>([^<]*)"#, in: html)
        let race = ArchiveHTML.firstCapture(#"(?m)^\s*last_race\s*:\s*(\{[^\r\n]*?\})"#, in: config)
            .flatMap { try? JSONDecoder().decode(LastRace.self, from: Data($0.utf8)) }

        return .init(
            nickname: Self.text(ArchiveHTML.firstCapture(#"(?is)<h1\b[^>]*class="member_name [^"]*"[^>]*>(.*?)</h1>"#, in: html)),
            portrait: portrait(className: "member_photo", in: html),
            skill: Self.text(skill),
            skillPoints: Self.text(ArchiveHTML.firstCapture(#"(?is)<b class="skill_points">(.*?)</b>"#, in: html)),
            distance: memberStat("distance", in: stats),
            lapCount: memberStat("laps", in: stats),
            sessions: statsTotal("sessions", in: stats),
            races: statsTotal("races", in: stats),
            lastRank: memberStat("rank", in: last),
            lastBestLap: race?.best_time_millisecond,
            lastLaps: race?.lapTimes ?? [],
            historyPageSize: hasHistory ? pageSize : nil
        )
    }

    static func parseMemberHistory(_ response: String) throws -> PrimoPersonalRacePage {
        let html = try memberResponse(response)
        let pattern = #"(?is)<table\b([^>]*class="ranking_table member_results"[^>]*)>"#
        guard let table = ArchiveHTML.firstCapture(pattern, in: html),
              let total = attribute("data-result_number", in: table).flatMap(Int.init), total >= 0 else {
            throw PrimoAccountError.format
        }
        let races = memberRows(in: html).compactMap { row -> PrimoPersonalRace? in
            guard let id = attribute("data-session_id", in: row.tag), !id.isEmpty,
                  let name = text(cell("race", in: row.content)) else { return nil }
            return .init(id: id, name: name, date: text(cell("date", in: row.content)), track: text(cell("track", in: row.content)),
                         kart: text(cell("kart", in: row.content)), rank: text(cell("rank", in: row.content)),
                         bestLap: text(cell("value", in: row.content)))
        }
        guard total == 0 || !races.isEmpty else { throw PrimoAccountError.format }
        let last = attribute("data-last_result", in: table).flatMap(Int.init) ?? total
        return PrimoPersonalRacePage(races: races, nextStart: last > 0 && last < total ? last + 1 : nil)
    }

    static func parseMemberStandings(_ response: String, memberID: String) throws -> [PrimoPersonalStanding] {
        let html = try memberResponse(response)
        guard html.contains("class=\"ranking_table\"") else { throw PrimoAccountError.format }
        return memberRows(in: html).compactMap { row in
            guard let name = text(cell("pseudo", in: row.content)) else { return nil }
            return .init(rank: text(cell("rank", in: row.content)), name: name, kart: text(cell("kart", in: row.content)),
                         bestLap: text(cell("value", in: row.content)), isMe: attribute("data-member_id", in: row.tag) == memberID,
                         linkedMemberID: linkedMemberID(in: row.tag))
        }
    }

    static func parseMemberCard(_ html: String) -> PrimoMemberCard {
        let container = ArchiveHTML.firstCapture(#"(?is)<[^>]+class="[^"]*\bstatus_card__qr\b[^"]*"[^>]*>\s*<canvas\b([^>]*)>"#, in: html)
        let payload = container.flatMap { htmlAttribute("data-code", in: $0) }
            .flatMap { (1...2953).contains($0.utf8.count) && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? $0 : nil }
        return PrimoMemberCard(portrait: portrait(className: "status_card__photo", in: html), qrPayload: payload)
    }

    static func linkedMemberID(in tag: String, center expectedCenter: String = center) -> String? {
        guard let onclick = htmlAttribute("onclick", in: tag),
              let link = ArchiveHTML.firstCapture(#"^\s*location\.href\s*=\s*['"]([^'"]+)['"]\s*;?\s*$"#, in: onclick),
              let url = URL(string: link, relativeTo: cabinet)?.absoluteURL, isCabinetURL(url), url.path == "/gokarts/member.php",
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.first(where: { $0.name == "center" })?.value == expectedCenter,
              let id = query.first(where: { $0.name == "member" })?.value,
              id == htmlAttribute("data-member_id", in: tag), id.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil else { return nil }
        return id
    }

    private static func portrait(className: String, in html: String) -> URL? {
        let pattern = #"(?is)<(?:div|img|span)\b([^>]*class="[^"]*\b\#(className)\b[^"]*"[^>]*)>"#
        guard let tag = ArchiveHTML.firstCapture(pattern, in: html) else { return nil }
        let background = htmlAttribute("style", in: tag)
            .flatMap { ArchiveHTML.firstCapture(#"(?i)url\(\s*['"]?([^'")]+)"#, in: $0) }
        guard let value = htmlAttribute("src", in: tag) ?? background,
              let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: cabinet)?.absoluteURL,
              isCabinetURL(url) else { return nil }
        return url
    }

    private static func htmlAttribute(_ name: String, in tag: String) -> String? {
        let pattern = #"(?is)(?:^|\s)\#(name)\s*=\s*(["'])(.*?)\1"#
        guard let match = ArchiveHTML.matches(pattern, in: tag).first,
              let value = ArchiveHTML.group(2, of: match, in: tag) else { return nil }
        return ArchiveHTML.decodedEntities(value)
    }

    private struct LastRace: Decodable {
        let laps: [[Int]]
        let best_time_millisecond: Int?

        var lapTimes: [PrimoMemberProfile.Lap] {
            var seen = Set<Int>()
            return laps.compactMap { lap -> PrimoMemberProfile.Lap? in
                guard lap.count >= 2, lap[0] > 0, lap[1] > 0, seen.insert(lap[0]).inserted else { return nil }
                return .init(number: lap[0], milliseconds: lap[1])
            }.sorted { $0.number < $1.number }
        }
    }

    private static func memberResponse(_ response: String) throws -> String {
        struct Response: Decodable { let html: String }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: Data(response.utf8)) else { throw PrimoAccountError.format }
        return decoded.html
    }

    private static func memberRows(in html: String) -> [(tag: String, content: String)] {
        ArchiveHTML.matches(#"(?is)<tr\b([^>]*)>(.*?)</tr>"#, in: html).compactMap { match in
            guard let tag = ArchiveHTML.group(1, of: match, in: html),
                  let content = ArchiveHTML.group(2, of: match, in: html) else { return nil }
            return (tag, content)
        }
    }

    private static func memberSection(_ name: String, in html: String) -> String? {
        ArchiveHTML.firstCapture(#"(?is)<section\b[^>]*class="member_section \#(name)"[^>]*>(.*?)</section>"#, in: html)
    }

    private static func memberStat(_ name: String, in html: String) -> String? {
        let pattern = #"(?is)<div\b[^>]*class="stat \#(name)"[^>]*>.*?<span class="stat_value">(.*?)</span>"#
        return text(ArchiveHTML.firstCapture(pattern, in: html))
    }

    private static func statsTotal(_ name: String, in html: String) -> String? {
        let pattern = #"(?is)<div\b[^>]*class="stats_total \#(name)"[^>]*>[^<]*(?:<!--.*?-->[^<]*)?<b>(.*?)</b>"#
        return text(ArchiveHTML.firstCapture(pattern, in: html))
    }

    private static func text(_ html: String?) -> String? {
        let value = html.map(ArchiveHTML.plainText)
        return value?.isEmpty == false ? value : nil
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
            guard let tag = ArchiveHTML.group(1, of: match, in: list), let id = htmlAttribute("data-id", in: tag),
                  let label = text(ArchiveHTML.group(2, of: match, in: list)) else { return }
            labels[id] = label
        }
    }
}

extension PrimoBestTimesClient.Page {
    func uniqueMember(named name: String) -> String? {
        guard memberFound == true else { return nil }
        let matches = rows.filter { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame }
        guard matches.count == 1 else { return nil }
        return matches.first?.linkedMemberID
    }
}

extension PrimoMemberProfile {
    // Apex omits the session ID from last_race. Never search older races for a similar finish.
    func latestRace(in history: [PrimoPersonalRace]) -> PrimoPersonalRace? {
        guard let race = history.first, let lastRank, !lastRank.isEmpty, let lastBestLap, lastBestLap > 0,
              race.rank == lastRank, ArchiveTime.milliseconds(race.bestLap) == lastBestLap else { return nil }
        return race
    }

    // Kart Center publishes no Apex ID. A search result only supplies a candidate.
    func confirms(_ finish: PilotRaceMatch.Finish) -> Bool {
        guard lastBestLap == finish.bestLap else { return false }
        if lastRank.flatMap(Int.init) == finish.position { return true }
        return finish.matchesSequence(lastLaps.map { LapResult(id: $0.number, number: $0.number, time: $0.milliseconds) })
    }
}
