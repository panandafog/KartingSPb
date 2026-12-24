import KartingCore
import Foundation

extension PrimoBestTimesClient {
    func personalLapDrivers(sessionID: String, cookies: PrimoCookies) async throws -> ([PrimoPersonalLapDriver], PrimoCookies) {
        let response = try await requestMobileHistory(form: PrimoCabinet.rosterFields(sessionID: sessionID), cookies: cookies)
        return (PrimoCabinet.parsePersonalLapDrivers(response.text), response.cookies)
    }

    func personalLaps(sessionID: String, driver: PrimoPersonalLapDriver, cookies: PrimoCookies) async throws -> ([LapResult], PrimoCookies) {
        var cookies = cookies
        for form in PrimoCabinet.lapRequests(sessionID: sessionID, driver: driver) {
            let response = try await requestMobileHistory(form: form, cookies: cookies)
            cookies = response.cookies
            let laps = try PrimoCabinet.parsePersonalLaps(response.text)
            if !laps.isEmpty { return (laps, cookies) }
        }
        return ([], cookies)
    }

    private func requestMobileHistory(form: [String: String], cookies: PrimoCookies) async throws -> (text: String, cookies: PrimoCookies) {
        let response = try await request(PrimoCabinet.mobileHistoryEndpoint, cookies: cookies, form: form, referer: PrimoCabinet.mobileHistoryPage)
        let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "not_log" { throw PrimoAccountError.expired }
        return (text, response.cookies)
    }
}
