import KartingCore
import Foundation

struct PrimoPersonalLapDriver: Identifiable, Sendable {
    let id: Int
    let name: String
    let rank: String?
    let bestLap: String?
    let memberID: String?
    let resultID: String?

    var canLoadLaps: Bool { resultID != nil || memberID != nil }
}

extension PrimoBestTimesClient {
    private static let mobileHistoryPage = URL(string: "https://app.primokarting.ru/gokarts/app/member_results.php?center=" + center)!
    private static let mobileHistoryEndpoint = URL(string: "https://app.primokarting.ru/gokarts/functions/request_app_member_results.php")!

    func personalLapDrivers(sessionID: String, cookies: PrimoCookies) async throws -> ([PrimoPersonalLapDriver], PrimoCookies) {
        let response = try await requestMobileHistory(form: ["type": "results_by_session", "session_id": sessionID], cookies: cookies)
        return (Self.parsePersonalLapDrivers(response.text), response.cookies)
    }

    func personalLaps(sessionID: String, driver: PrimoPersonalLapDriver, cookies: PrimoCookies) async throws -> ([LapResult], PrimoCookies) {
        var cookies = cookies
        if let resultID = driver.resultID {
            let result = try await requestPersonalLaps(sessionID: sessionID, resultID: resultID, memberID: "", cookies: cookies)
            if !result.0.isEmpty { return result }
            cookies = result.1
        }
        guard let memberID = driver.memberID else { return ([], cookies) }
        return try await requestPersonalLaps(sessionID: sessionID, resultID: "", memberID: memberID, cookies: cookies)
    }

    private func requestPersonalLaps(sessionID: String, resultID: String, memberID: String,
                                     cookies: PrimoCookies) async throws -> ([LapResult], PrimoCookies) {
        let form = ["type": "results_by_lap", "session_id": sessionID, "result_id": resultID, "member_id": memberID]
        let response = try await requestMobileHistory(form: form, cookies: cookies)
        return (try Self.parsePersonalLaps(response.text), response.cookies)
    }

    private func requestMobileHistory(form: [String: String], cookies: PrimoCookies) async throws -> (text: String, cookies: PrimoCookies) {
        let response = try await request(Self.mobileHistoryEndpoint, cookies: cookies, form: form, referer: Self.mobileHistoryPage)
        let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "not_log" { throw PrimoAccountError.expired }
        return (text, response.cookies)
    }

    static func parsePersonalLapDrivers(_ html: String) -> [PrimoPersonalLapDriver] {
        let pattern = #"(?is)<div\b([^>]*class=["'][^"']*\brow\b[^"']*["'][^>]*)>"#
        let rows = ArchiveHTML.matches(pattern, in: html)
        let page = html as NSString
        return rows.enumerated().compactMap { index, row in
            guard let tag = ArchiveHTML.group(1, of: row, in: html) else { return nil }
            let start = NSMaxRange(row.range)
            let end = index + 1 < rows.count ? rows[index + 1].range.location : page.length
            let body = page.substring(with: NSRange(location: start, length: end - start))
            guard let name = mobileRowValue("name", in: body) else { return nil }
            return .init(id: index, name: name, rank: mobileRowValue("rank", in: body), bestLap: mobileRowValue("time", in: body),
                         memberID: positiveIdentifier(attribute("data-member", in: tag)),
                         resultID: positiveIdentifier(attribute("data-result", in: tag)))
        }
    }

    static func parsePersonalLaps(_ text: String) throws -> [LapResult] {
        if text.isEmpty || text == "error" { return [] }
        let rows = try JSONDecoder().decode([PersonalLapPayload].self, from: Data(text.utf8))
        var laps: [Int: LapResult] = [:]
        for row in rows {
            guard let number = row.lap, number > 0 else { continue }
            let time = positive(row.time_millisecond)
            let sectors = [row.sector_1_millisecond, row.sector_2_millisecond, row.sector_3_millisecond,
                           row.sector_4_millisecond, row.sector_5_millisecond].map(positive)
            guard time != nil || sectors.contains(where: { $0 != nil }) else { continue }
            if laps[number]?.time != nil && time == nil { continue }
            laps[number] = LapResult(id: number, number: number, time: time, sectors: sectors)
        }
        return laps.values.sorted { $0.id < $1.id }
    }

    private static func mobileRowValue(_ name: String, in row: String) -> String? {
        let pattern = #"(?is)<div\b[^>]*class=["'][^"']*\b\#(name)\b[^"']*["'][^>]*>(.*?)</div>"#
        return ArchiveHTML.firstCapture(pattern, in: row).map(ArchiveHTML.plainText).flatMap(PrimoHTML.value)
    }

    private static func positiveIdentifier(_ value: String?) -> String? {
        guard let value, value.wholeMatch(of: /[1-9][0-9]{0,19}/) != nil else { return nil }
        return value
    }

    private static func positive(_ value: Int?) -> Int? {
        guard let value, value > 0 else { return nil }
        return value
    }

    private struct PersonalLapPayload: Decodable {
        let lap: Int?
        let time_millisecond: Int?
        let sector_1_millisecond: Int?
        let sector_2_millisecond: Int?
        let sector_3_millisecond: Int?
        let sector_4_millisecond: Int?
        let sector_5_millisecond: Int?
    }
}
