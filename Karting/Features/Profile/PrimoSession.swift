import KartingCore
import SwiftUI

@MainActor
@Observable
final class PrimoSession {
    enum Status {
        case checking, signedOut, unavailable(String), signedIn(PrimoBestTimesClient.Ranking)
    }

    private(set) var status: Status = .checking
    private(set) var didExpire = false
    @ObservationIgnored private let client: PrimoBestTimesClient
    @ObservationIgnored private let watchCache: WatchRaceCache?
    @ObservationIgnored private var account: PrimoBestTimesClient.Account?
    @ObservationIgnored private var remembersLogin = true
    @ObservationIgnored private var persistedCookies: PrimoCookies?
    @ObservationIgnored private var credentials: PrimoBestTimesClient.Credentials?
    @ObservationIgnored private(set) var thumbnails = PrimoThumbnails()
    private struct Dashboard {
        var times = TabCache<PrimoBestTimesClient.Selection, PrimoBestTimesClient.Page>(seconds: 300)
        var profile: PrimoMemberProfile?
        var linkedProfiles = TabCache<String, PrimoMemberProfile>(seconds: 300)
        var progress: [PrimoProgressSeries]?
        var history: (count: Int, page: PrimoPersonalRacePage)?
    }

    private var dashboard = Dashboard()
    @ObservationIgnored private var mobileCookies = PrimoCookies()
    @ObservationIgnored private var mobileLogin: Task<PrimoCookies, Error>?
    @ObservationIgnored private var restoration: Task<Void, Never>?
    @ObservationIgnored private var recovery: Task<PrimoBestTimesClient.Account, Error>?
    @ObservationIgnored private var profileReads: [String?: Task<PrimoMemberProfile, Error>] = [:]
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var generation = 0

    init(client: PrimoBestTimesClient = .init(), watchCache: WatchRaceCache? = nil) {
        self.client = client
        self.watchCache = watchCache
    }

    #if DEBUG
    var debugBrowserCookies: [HTTPCookie] { account?.cookies.webCookies ?? [] }
    #endif

    func restore() async {
        if let restoration {
            await restoration.value
            return
        }
        switch status {
        case .checking, .unavailable: break
        case .signedOut, .signedIn: return
        }
        let attempt = revision
        status = .checking
        let task = Task {
            await restoreSavedLogin(revision: attempt)
            if revision == attempt { restoration = nil }
        }
        restoration = task
        await task.value
    }

    private func restoreSavedLogin(revision attempt: Int) async {
        do {
            try checkRevision(attempt)
            guard let saved = try client.savedLogin() else {
                try? watchCache?.remove(.primo)
                status = .signedOut
                return
            }
            credentials = saved.credentials
            remembersLogin = true
            persistedCookies = saved.cookies
            do {
                guard let cookies = saved.cookies else { throw PrimoAccountError.expired }
                let restored = try await client.restore(cookies: cookies)
                try checkRevision(attempt)
                if let credentials, credentials.memberID != restored.ranking.memberID {
                    throw PrimoAccountError.expired
                }
                accept(restored, credentials: credentials)
            } catch PrimoAccountError.expired {
                _ = try await reconnect(revision: attempt, generation: generation)
            }
        } catch {
            guard revision == attempt, !Task.isCancelled else { return }
            if case .checking = status { status = .unavailable(error.localizedDescription) }
        }
    }

    func signIn(login: String, password: String, remember: Bool = true) async throws {
        cancelPendingConnections()
        let attempt = revision
        let signedIn = try await client.signIn(login: login, password: password)
        try checkRevision(attempt)
        let credentials = PrimoBestTimesClient.Credentials(login: login, password: password, memberID: signedIn.ranking.memberID)
        try watchCache?.remove(.primo)
        if remember {
            try client.save(cookies: signedIn.cookies, credentials: credentials)
        } else {
            try client.clear()
        }
        if account != nil { cancelPendingConnections() }
        remembersLogin = remember
        persistedCookies = remember ? signedIn.cookies : nil
        accept(signedIn, credentials: credentials)
    }

    func signOut() throws {
        try watchCache?.remove(.primo)
        try client.clear()
        cancelPendingConnections()
        account = nil
        credentials = nil
        persistedCookies = nil
        status = .signedOut
        didExpire = false
    }

    func page(selection: PrimoBestTimesClient.Selection, start: Int) async throws -> PrimoBestTimesClient.Page {
        let canCache = start == 1 && selection.search.isEmpty
        if canCache, let page = dashboard.times.value(for: selection) { return page }
        let page = try await withAccount { try await client.page(selection: selection, start: start, account: $0) }
        if canCache { dashboard.times.save(page, for: selection) }
        return page
    }

    var lastProfile: PrimoMemberProfile? { dashboard.profile }
    var lastProgress: [PrimoProgressSeries]? { dashboard.progress }

    func profilePreview(linkedMemberID: String?) -> PrimoMemberProfile? {
        guard let linkedMemberID else { return lastProfile }
        return dashboard.linkedProfiles.value(for: linkedMemberID)
    }

    func lastHistory(count: Int) -> PrimoPersonalRacePage? {
        dashboard.history?.count == count ? dashboard.history?.page : nil
    }

    func memberProfile(linkedMemberID: String? = nil) async throws -> PrimoMemberProfile {
        try Task.checkCancellation()
        let attempt = revision
        let request: Task<PrimoMemberProfile, Error>
        if let current = profileReads[linkedMemberID] {
            request = current
        } else {
            request = Task {
                defer { if revision == attempt { profileReads[linkedMemberID] = nil } }
                let profile = try await withAccount { try await client.memberProfile(account: $0, linkedMemberID: linkedMemberID) }
                try checkRevision(attempt)
                if let linkedMemberID {
                    dashboard.linkedProfiles.save(profile, for: linkedMemberID)
                } else {
                    dashboard.profile = profile
                }
                return profile
            }
            profileReads[linkedMemberID] = request
        }
        let profile = try await request.value
        try checkRevision(attempt)
        return profile
    }

    func memberCard() async throws -> PrimoMemberCard {
        try await withAccount { try await client.memberCard(account: $0) }
    }

    func portrait(at url: URL) async throws -> Data {
        try await withAccount { try await client.portrait(at: url, cookies: $0.cookies) }
    }

    func mobileProgress() async throws -> [PrimoProgressSeries] {
        let progress = try await withMobileAccount { try await client.mobileProgress(cookies: $0) }
        dashboard.progress = progress
        return progress
    }

    func personalLapDrivers(sessionID: String) async throws -> [PrimoPersonalLapDriver] {
        try await withMobileAccount { try await client.personalLapDrivers(sessionID: sessionID, cookies: $0) }
    }

    func personalLaps(sessionID: String, driver: PrimoPersonalLapDriver) async throws -> [LapResult] {
        try await withMobileAccount { try await client.personalLaps(sessionID: sessionID, driver: driver, cookies: $0) }
    }

    private func withMobileAccount<Value>(_ load: (PrimoCookies) async throws -> (Value, PrimoCookies)) async throws -> Value {
        let attempt = revision
        var cookies = try await mobileSession(revision: attempt)
        try checkRevision(attempt)
        let result: (Value, PrimoCookies)
        do {
            result = try await load(cookies)
        } catch PrimoAccountError.expired {
            try checkRevision(attempt)
            if mobileCookies == cookies { mobileCookies = PrimoCookies() }
            cookies = try await mobileSession(revision: attempt)
            try checkRevision(attempt)
            result = try await load(cookies)
        }
        try checkRevision(attempt)
        if mobileCookies == cookies { mobileCookies = result.1 }
        return result.0
    }

    private func mobileSession(revision attempt: Int) async throws -> PrimoCookies {
        guard let credentials, account != nil else { throw PrimoAccountError.expired }
        if !mobileCookies.isEmpty { return mobileCookies }
        if let mobileLogin { return try await mobileLogin.value }
        let task = Task {
            defer { if revision == attempt { mobileLogin = nil } }
            let cookies = try await client.signInToMobile(using: credentials)
            try checkRevision(attempt)
            mobileCookies = cookies
            return cookies
        }
        mobileLogin = task
        return try await task.value
    }

    func memberHistory(start: Int, count: Int) async throws -> PrimoPersonalRacePage {
        let page = try await withAccount { try await client.memberHistory(account: $0, start: start, count: count) }
        if start == 1 { dashboard.history = (count, page) }
        return page
    }

    func memberStandings(race: PrimoPersonalRace) async throws -> [PrimoPersonalStanding] {
        try await withAccount { try await client.memberStandings(account: $0, race: race) }
    }

    private func withAccount<Value>(
        _ load: (PrimoBestTimesClient.Account) async throws -> (Value, PrimoCookies)
    ) async throws -> Value {
        guard let account else { throw PrimoAccountError.expired }
        let attempt = revision
        let session = generation
        do {
            return try await read(using: account, revision: attempt, generation: session, load)
        } catch PrimoAccountError.expired {
            try checkRevision(attempt)
            let renewed = try await reconnect(revision: attempt, generation: session)
            try checkRevision(attempt)
            return try await read(using: renewed, revision: attempt, generation: generation, load)
        }
    }

    private func read<Value>(
        using account: PrimoBestTimesClient.Account, revision attempt: Int, generation session: Int,
        _ load: (PrimoBestTimesClient.Account) async throws -> (Value, PrimoCookies)
    ) async throws -> Value {
        guard !account.cookies.isEmpty else { throw PrimoAccountError.expired }
        let (value, cookies) = try await load(account)
        try checkRevision(attempt)
        if generation == session, self.account?.cookies == account.cookies {
            guard !cookies.isEmpty else { throw PrimoAccountError.expired }
            self.account?.cookies = cookies
            persistIfChanged(cookies)
        }
        return value
    }

    private func reconnect(revision attempt: Int, generation session: Int) async throws -> PrimoBestTimesClient.Account {
        try checkRevision(attempt)
        if let recovery { return try await recovery.value }
        if generation != session, let account { return account }
        guard let credentials else {
            try forgetExpiredLogin()
            throw PrimoAccountError.expired
        }
        let task = Task {
            defer { if revision == attempt { recovery = nil } }
            do {
                let renewed = try await client.signIn(login: credentials.login, password: credentials.password)
                try checkRevision(attempt)
                guard renewed.ranking.memberID == credentials.memberID else { throw PrimoAccountError.credentials }
                accept(renewed, credentials: credentials)
                return renewed
            } catch PrimoAccountError.credentials {
                try checkRevision(attempt)
                try forgetExpiredLogin()
                throw PrimoAccountError.credentials
            }
        }
        recovery = task
        return try await task.value
    }

    private func checkRevision(_ attempt: Int) throws {
        try Task.checkCancellation()
        guard revision == attempt else { throw CancellationError() }
    }

    // A verified, previously remembered login remains usable if Keychain is
    // temporarily unavailable. The next successful read retries the write.
    private func persistIfChanged(_ cookies: PrimoCookies) {
        guard remembersLogin, cookies != persistedCookies else { return }
        do {
            try client.save(cookies: cookies, credentials: credentials)
            persistedCookies = cookies
        } catch { return }
    }

    private func accept(_ account: PrimoBestTimesClient.Account, credentials: PrimoBestTimesClient.Credentials?) {
        self.account = account
        self.credentials = credentials
        persistIfChanged(account.cookies)
        generation += 1
        didExpire = false
        status = .signedIn(account.ranking)
        prepareWatchTiming(account)
    }

    private func forgetExpiredLogin() throws {
        do {
            try signOut()
            didExpire = true
        } catch {
            cancelPendingConnections()
            account = nil
            credentials = nil
            persistedCookies = nil
            status = .unavailable(error.localizedDescription)
            throw error
        }
    }

    func clearTabCache() { dashboard = Dashboard() }

    private func cancelPendingConnections() {
        clearTabCache()
        revision += 1
        for read in profileReads.values { read.cancel() }
        profileReads.removeAll()
        thumbnails.cache.clear()
        thumbnails = PrimoThumbnails()
        mobileCookies = PrimoCookies()
        mobileLogin?.cancel()
        mobileLogin = nil
        restoration?.cancel()
        restoration = nil
        recovery?.cancel()
        recovery = nil
    }
}

extension PrimoSession {
    var watchTimingPilot: WatchRacePilot? {
        guard remembersLogin else { return nil }
        switch status {
        case .checking, .unavailable: return watchCache?.read(.primo)?.pilot
        case .signedOut, .signedIn: return nil
        }
    }

    private func prepareWatchTiming(_ account: PrimoBestTimesClient.Account) {
        if remembersLogin, let watchCache {
            if let pilot = WatchRacePilot(track: .primo, id: account.ranking.memberID, nickname: account.ranking.nickname) {
                watchCache.prepare(pilot)
            } else {
                try? watchCache.remove(.primo)
            }
        }
    }
}

// The dashboard can issue a new QR while the same member remains signed in.
@MainActor
@Observable
final class PrimoCardState {
    private(set) var payload: String?
    private(set) var portrait: URL?
    private(set) var request = 0
    private(set) var loading = true
    var failed: Bool { !loading && payload == nil }
    var expanded = false {
        didSet { if expanded && !oldValue { refresh() } }
    }

    func refresh() {
        payload = nil
        loading = true
        request += 1
    }

    func load(_ fetch: () async throws -> PrimoMemberCard) async {
        guard loading else { return }
        let current = request
        let result = try? await fetch()
        guard !Task.isCancelled, current == request else { return }
        if let result { portrait = result.portrait }
        payload = result?.qrPayload
        loading = false
    }
}
