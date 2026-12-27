import KartingCore
import Foundation

extension PrimoBestTimesClient {
    func memberProfile(account: Account, linkedMemberID: String? = nil) async throws -> (PrimoMemberProfile, PrimoCookies) {
        let memberID = linkedMemberID ?? account.ranking.memberID
        let result = try await request(PrimoCabinet.memberURL(memberID, own: linkedMemberID == nil), cookies: account.cookies, retry: true)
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
        let form = PrimoCabinet.historyFields(memberID: memberID, start: start, count: count)
        let result = try await request(PrimoCabinet.profileEndpoint, cookies: account.cookies, form: form,
                                       referer: PrimoCabinet.memberURL(memberID))
        return (try Self.decode { try PrimoCabinet.parseMemberHistory(result.text) }, result.cookies)
    }

    func memberStandings(account: Account, race: PrimoPersonalRace) async throws -> ([PrimoPersonalStanding], PrimoCookies) {
        let memberID = account.ranking.memberID
        let form = PrimoCabinet.standingsFields(sessionID: race.id)
        let result = try await request(PrimoCabinet.profileEndpoint, cookies: account.cookies, form: form,
                                       referer: PrimoCabinet.memberURL(memberID))
        return (try Self.decode { try PrimoCabinet.parseMemberStandings(result.text, memberID: memberID) }, result.cookies)
    }
}

extension PrimoBestTimesClient {
    func signInToMobile(using credentials: Credentials) async throws -> PrimoCookies {
        let entry = try await request(PrimoCabinet.mobileLogin, cookies: .init())
        var form = PrimoCabinet.mobileLoginFields(login: credentials.login)
        form["password"] = credentials.password
        let result = try await request(PrimoCabinet.mobileLoginEndpoint, cookies: entry.cookies, form: form,
                                       referer: PrimoCabinet.mobileLogin)
        try Self.decode { try PrimoCabinet.checkLogin(result.text) }
        guard !result.cookies.isEmpty else { throw PrimoAccountError.credentials }
        return result.cookies
    }

    func mobileProgress(cookies: PrimoCookies) async throws -> ([PrimoProgressSeries], PrimoCookies) {
        let response = try await request(PrimoCabinet.mobileProgress, cookies: cookies)
        let payload = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if payload == "not_log" { throw PrimoAccountError.expired }
        return (try Self.decode { try PrimoCabinet.parseMobileProgress(payload) }, response.cookies)
    }
}
