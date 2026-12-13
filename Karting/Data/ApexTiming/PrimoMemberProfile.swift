import Foundation

struct PrimoMemberProfile {
    struct Lap: Identifiable {
        var id: Int { number }
        let number: Int
        let milliseconds: Int
    }

    let nickname: String?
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

struct PrimoPersonalRace: Identifiable {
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
}

extension PrimoBestTimesClient {
    private static let profileEndpoint = URL(string: "functions/request_member_profile.php", relativeTo: cabinet)!.absoluteURL

    func memberProfile(account: Account) async throws -> (PrimoMemberProfile, PrimoCookies) {
        let result = try await request(Self.memberURL(account.ranking.memberID), cookies: account.cookies)
        return (try Self.parseMemberProfile(result.text, memberID: account.ranking.memberID), result.cookies)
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

    private static func memberURL(_ memberID: String) -> URL {
        var parts = URLComponents(url: URL(string: "member.php", relativeTo: cabinet)!.absoluteURL, resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "center", value: center), .init(name: "member", value: memberID), .init(name: "mode", value: "profile")]
        return parts.url!
    }
}

extension PrimoBestTimesClient {
    static func parseMemberProfile(_ html: String, memberID: String) throws -> PrimoMemberProfile {
        guard let config = ArchiveHTML.firstCapture(#"(?s)\bvar\s+member_config\s*=\s*\{(.*?)\};"#, in: html),
              configValue("member_id", in: config) == memberID else { throw PrimoAccountError.format }
        guard ArchiveHTML.firstCapture(#"(?m)^\s*own_profile\s*:\s*(true|false)"#, in: config) == "true" else {
            throw PrimoAccountError.expired
        }
        let hasHistory = ArchiveHTML.firstCapture(#"(?m)^\s*use_members_results\s*:\s*(true|false)"#, in: config) == "true"
        let pageSize = configValue("count", in: config).flatMap(Int.init).flatMap { (1...100).contains($0) ? $0 : nil }
        if hasHistory, pageSize == nil { throw PrimoAccountError.format }

        let stats = memberSection("statistics", in: html) ?? ""
        let last = memberSection("last_race", in: html) ?? ""
        let skill = ArchiveHTML.firstCapture(#"(?is)<span\b[^>]*class="skill_name"[^>]*>([^<]*)"#, in: html)
        let race = ArchiveHTML.firstCapture(#"(?m)^\s*last_race\s*:\s*(\{[^\r\n]*?\})"#, in: config)
            .flatMap { try? JSONDecoder().decode(LastRace.self, from: Data($0.utf8)) }

        return .init(
            nickname: Self.text(ArchiveHTML.firstCapture(#"(?is)<h1\b[^>]*class="member_name [^"]*"[^>]*>(.*?)</h1>"#, in: html)),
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
                         bestLap: text(cell("value", in: row.content)), isMe: attribute("data-member_id", in: row.tag) == memberID)
        }
    }

    private struct LastRace: Decodable {
        let laps: [[Int]]
        let best_time_millisecond: Int?

        var lapTimes: [PrimoMemberProfile.Lap] {
            var seen = Set<Int>()
            return laps.compactMap { lap in
                guard lap.count >= 2, lap[0] > 0, lap[1] > 0, seen.insert(lap[0]).inserted else { return nil }
                return .init(number: lap[0], milliseconds: lap[1])
            }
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
