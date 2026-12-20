import Foundation

actor ActivityBoxAccountClient: ActivityBoxAccounts {
    private struct CachedProfile: Codable {
        let sessionKey: Data
        let profile: ActivityBoxProfile
    }
    private let http: any HTTPTransport
    private let keychain: any ActivityBoxTrackStorage
    private let profileCache: any ActivityBoxTrackStorage
    private let signInCodeStore: any ActivityBoxTrackStorage
    private var historicalRankings = HistoricalRankingCache()
    private var pending: [RaceTrack: PendingLogin] = [:]
    private var signingIn: Set<RaceTrack> = []
    private var renewals: [RaceTrack: Renewal] = [:]
    private var raceLicenseDebug: [RaceTrack: [String: String]] = [:]
    private let portraits: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 128
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    init(http: any HTTPTransport, keychain: any ActivityBoxTrackStorage = ActivityBoxKeychain(),
         profileCache: any ActivityBoxTrackStorage = ActivityBoxKeychain(service: "com.panandafog.karting.activitybox.profile"),
         signInCodeStore: any ActivityBoxTrackStorage = ActivityBoxKeychain(service: "com.panandafog.karting.activitybox.login-codes")) {
        self.http = http
        self.keychain = keychain
        self.profileCache = profileCache
        self.signInCodeStore = signInCodeStore
    }

    func hasSavedSession(on track: RaceTrack) throws -> Bool {
        try savedSession(on: track)?.deviceToken != nil
    }

    func raceLicenseDebugReport(on track: RaceTrack) -> String {
        let session = try? savedSession(on: track)
        let diagnostics = raceLicenseDebug[track] ?? [:]
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let steps = ["login.basicLogin (confirmation)", "personal profile", "person.hasPerson"]
        let lines = [
            "Activity Box · race license QR · build \(version)",
            "Track: \(track.rawValue)",
            "Saved session: \(session?.deviceToken == nil ? "no" : "yes")",
            "person.hasPerson route in saved catalogue: \(session?.routes["person.hasPerson"] == nil ? "no" : "yes")",
            "QR available: \(session?.raceLicenseQR == nil ? "no" : "yes")"
        ] + steps.map { "\($0): \(diagnostics[$0] ?? "not observed since launch")" }
        return lines.joined(separator: "\n")
    }

    func cachedAccount(on track: RaceTrack) throws -> ActivityBoxAccount? {
        guard let session = try savedSession(on: track), let sessionKey = session.profileCacheKey,
              let data = try? profileCache.load(for: track),
              let cached = try? JSONDecoder().decode(CachedProfile.self, from: data),
              cached.sessionKey == sessionKey else { return nil }
        return ActivityBoxAccount(
            profile: cached.profile, races: [], historyUnavailable: true,
            raceLicenseQR: session.raceLicenseQR, raceLicenseSignInCode: raceLicenseSignInCode(for: session, on: track)
        )
    }

    func account(on track: RaceTrack) async throws -> ActivityBoxAccount? {
        guard let session = try savedSession(on: track), session.deviceToken != nil else { return nil }
        async let historyData = get("activity-history.list", session: session, on: track)
        let profile: ActivityBoxProfile
        let action = profileAction(for: session)
        do {
            let data = try await get(action, session: session, on: track)
            raceLicenseDebug[track, default: [:]]["personal profile"] = "\(action) · \(Self.raceLicenseResponseShape(data))"
            profile = try JSONDecoder().decode(ActivityBoxProfile.self, from: data)
            if let current = try savedSession(on: track), current.matchesAuthorization(session), current.signInAddress == nil {
                _ = rememberProfileEmail(from: data, session: current, on: track)
            }
        } catch ActivityBoxAccountError.signInRequired {
            return nil
        } catch {
            if !(error is DecodingError) {
                raceLicenseDebug[track, default: [:]]["personal profile"] = "\(action) · \(Self.raceLicenseError(error))"
            }
            throw error
        }
        let races: [ActivityBoxRaceSummary]?
        do {
            races = try await ActivityBoxRaceSummary.decodeList(historyData)
        } catch {
            try Task.checkCancellation()
            races = nil
        }
        if let current = try savedSession(on: track), current.matchesAuthorization(session),
           let key = current.profileCacheKey, current.raceLicenseQR == nil {
            await recoverRaceLicense(on: track, sessionKey: key)
        }
        try Task.checkCancellation()
        guard let current = try savedSession(on: track) else { return nil }
        guard current.matchesAuthorization(session), let key = current.profileCacheKey else { throw CancellationError() }
        try? profileCache.save(JSONEncoder().encode(CachedProfile(sessionKey: key, profile: profile)), for: track)
        return ActivityBoxAccount(
            profile: profile, races: races ?? [], historyUnavailable: races == nil,
            raceLicenseQR: current.raceLicenseQR, raceLicenseSignInCode: raceLicenseSignInCode(for: current, on: track)
        )
    }

    func recentRaces(on track: RaceTrack) async throws -> [ActivityBoxRaceSummary]? {
        guard let response = try await readWithCurrentRoutes("activity-history.list", on: track) else { return nil }
        return try ActivityBoxRaceSummary.decodeList(response.data)
    }

    func personalProtocols(on track: RaceTrack, limit: Int?) async throws -> [ActivityBoxProtocolEntry]? {
        guard let session = try savedSession(on: track), let history = try await recentRaces(on: track),
              try savedSession(on: track)?.matchesAuthorization(session) == true else { return nil }
        let races = history.prefix(limit ?? history.count)
        var indexed: [String: ActivityBoxProtocolEntry] = [:]
        let batchSize = 4
        for offset in stride(from: 0, to: races.count, by: batchSize) {
            try Task.checkCancellation()
            guard try savedSession(on: track)?.matchesAuthorization(session) == true else { return nil }
            let batch = races.dropFirst(offset).prefix(batchSize)
            await withTaskGroup(of: ActivityBoxProtocolEntry.self) { group in
                for race in batch {
                    group.addTask {
                        let roster = try? await self.searchRoster(race.id, session: session, on: track)
                        return ActivityBoxProtocolEntry(race: race, roster: roster)
                    }
                }
                for await protocolEntry in group { indexed[protocolEntry.id] = protocolEntry }
            }
        }
        try Task.checkCancellation()
        guard try savedSession(on: track)?.matchesAuthorization(session) == true else { return nil }
        return races.compactMap { indexed[$0.id] }
    }

    // Bulk search needs the complete entry list, including non-starters. Fetch both sources only for individual results.
    private func searchRoster(_ raceID: String, session: ActivityBoxSession, on track: RaceTrack) async throws -> [ActivityBoxProtocolPilot] {
        let query = [URLQueryItem(name: "sessionId", value: raceID)]
        do {
            let history = try await get("activity-history.details", session: session, on: track, query: query, retry: false)
            if let roster = ActivityBoxRaceParser.historyRoster(in: history, raceID: raceID), !roster.isEmpty { return roster }
        } catch let error as HTTPResponseError where error.status == 401 || error.status == 403 {
            throw error
        } catch {
            try Task.checkCancellation()
        }
        let data = try await get("racestatistics.session", session: session, on: track, query: query)
        return try ActivityBoxRaceParser.roster(in: data)
    }

    func liveEndpoint(on track: RaceTrack) async throws -> ActivityBoxLiveEndpoint {
        guard let response = try await readWithCurrentRoutes("livetiming.settings", on: track, retry: false) else {
            throw ActivityBoxAccountError.signInRequired
        }
        return try ActivityBoxLiveEndpoint(settings: response.data, venue: response.venue)
    }

    func racingPortrait(personID: String, on track: RaceTrack) async -> Data? {
        guard let personID = ActivityBoxPilotIdentity.id(personID),
              let session = try? savedSession(on: track), session.deviceToken != nil else { return nil }
        let key = "\(track.rawValue):\(personID)" as NSString
        if let cached = portraits.object(forKey: key) { return cached as Data }
        let query = [URLQueryItem(name: "personId", value: personID),
                     URLQueryItem(name: "width", value: "256"), URLQueryItem(name: "height", value: "256")]
        guard let data = try? await readWithCurrentRoutes("person.picture", on: track, query: query, accept: "image/*", retry: false)?.data,
              !Task.isCancelled, !data.isEmpty, data.count <= 5_000_000,
              (try? savedSession(on: track)?.matchesAuthorization(session)) == true else { return nil }
        portraits.setObject(data as NSData, forKey: key, cost: data.count)
        return data
    }

    private func readWithCurrentRoutes(
        _ action: String, on track: RaceTrack, query: [URLQueryItem] = [], accept: String = "application/json", retry: Bool = true
    ) async throws -> (data: Data, venue: String)? {
        guard let saved = try savedSession(on: track) else { return nil }
        let session: ActivityBoxSession
        do {
            session = if saved.routes[action] == nil {
                try await ActivityBoxBootstrap(http: http).refreshRoutes(for: saved)
            } else {
                saved
            }
        } catch let error as HTTPResponseError where error.status == 401 {
            let renewed = try await renewAuthorization(saved, on: track)
            let data = try await performRead(action, session: renewed, query: query, accept: accept, retry: retry)
            try Task.checkCancellation()
            guard try savedSession(on: track)?.matchesAuthorization(renewed) == true else { return nil }
            return (data, renewed.venue)
        }
        let data = try await get(action, session: session, on: track, query: query, accept: accept, retry: retry)
        try Task.checkCancellation()
        guard let current = try savedSession(on: track), current.matchesAuthorization(saved) else { return nil }
        if !current.matchesTokens(saved) { return (data, current.venue) }
        var savedWithCurrentMetadata = saved
        var refreshedWithCurrentMetadata = session
        savedWithCurrentMetadata.signInAddress = current.signInAddress
        refreshedWithCurrentMetadata.signInAddress = current.signInAddress
        savedWithCurrentMetadata.raceLicenseTag = current.raceLicenseTag
        refreshedWithCurrentMetadata.raceLicenseTag = current.raceLicenseTag
        guard current == savedWithCurrentMetadata || current == refreshedWithCurrentMetadata else { return nil }
        if current == savedWithCurrentMetadata, refreshedWithCurrentMetadata != current {
            try keychain.save(JSONEncoder().encode(refreshedWithCurrentMetadata), for: track)
        }
        return (data, session.venue)
    }
}

extension ActivityBoxAccountClient {
    private func readClubData<T: Decodable>(
        _ type: T.Type, action: String, track: RaceTrack, query: [URLQueryItem] = []
    ) async throws -> T {
        guard let response = try await readWithCurrentRoutes(action, on: track, query: query) else {
            throw ActivityBoxAccountError.signInRequired
        }
        return try JSONDecoder().decode(type, from: response.data)
    }

    func membershipStatus(on track: RaceTrack) async throws -> ClubMembershipStatus {
        try await readClubData(ClubMembershipStatus.self, action: "person.hasValidMembershipsV2", track: track)
    }

    func orders(on track: RaceTrack) async throws -> [ClubOrder] {
        let orders = try await readClubData([ClubOrder].self, action: "orders.listV2", track: track)
        return orders.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    func receipt(for bill: ClubOrder.Bill, on track: RaceTrack) async throws -> Data {
        guard !bill.id.isEmpty, let session = try savedSession(on: track) else { throw ActivityBoxAccountError.signInRequired }
        let action = "orders.downloadReceipt"
        let active: ActivityBoxSession
        if session.routes[action] == nil {
            active = try await ActivityBoxBootstrap(http: http).refreshRoutes(for: session)
        } else {
            active = session
        }
        let data: Data
        do {
            data = try await downloadReceipt(bill, session: active)
        } catch let error as HTTPResponseError where error.status == 401 {
            let renewed = try await renewAuthorization(session, on: track)
            data = try await downloadReceipt(bill, session: renewed)
        }
        try Task.checkCancellation()
        guard try savedSession(on: track)?.matchesAuthorization(session) == true else { throw CancellationError() }
        guard data.starts(with: "%PDF-".utf8) else { throw ActivityBoxAccountError.unavailable }
        return data
    }

    private func downloadReceipt(_ bill: ClubOrder.Bill, session: ActivityBoxSession) async throws -> Data {
        let request = try session.request("orders.downloadReceipt", method: "POST", body: JSONEncoder().encode([bill.id]),
                                          accept: "application/pdf", timeout: 60)
        return try await http.data(for: request, retry: false)
    }

    func raceCards(for raceID: String, on track: RaceTrack) async throws -> RaceCards {
        try await readClubData(RaceCards.self, action: "activity-history.activity-results", track: track,
                               query: [.init(name: "sessionId", value: raceID)])
    }

    func schedule(on track: RaceTrack) async throws -> ClubDashboardItem.Schedule? {
        let items = try await readClubData([ClubDashboardItem].self, action: "dashboard.dataV7", track: track,
                                           query: [.init(name: "deviceLoginState", value: "1")])
        return items.compactMap(\.schedule).first
    }

    func messages(on track: RaceTrack) async throws -> [ClubMessage] {
        try await readClubData([ClubMessage].self, action: "inbox.messages", track: track)
    }
}

extension ActivityBoxAccountClient {
    func race(_ summary: ActivityBoxRaceSummary, on track: RaceTrack) async throws -> HeatDetails {
        guard let session = try savedSession(on: track) else { throw ActivityBoxAccountError.signInRequired }
        let query = [URLQueryItem(name: "sessionId", value: summary.id)]
        async let laps = get("racestatistics.laps", session: session, on: track, query: query)
        let results = try await personalResults(query: query, session: session, on: track)
        let history = try await supplementalHistory(in: results, query: query, session: session, on: track)
        let lapData = try? await laps
        try Task.checkCancellation()
        guard try savedSession(on: track)?.matchesAuthorization(session) == true else { throw ActivityBoxAccountError.signInRequired }
        return try ActivityBoxRaceParser.details(summary, results: results.data, laps: lapData, includeBestLapGaps: true, history: history)
    }

    func enrichedProtocol(_ entry: ActivityBoxProtocolEntry, on track: RaceTrack) async throws -> ActivityBoxProtocolEntry? {
        guard let session = try savedSession(on: track), session.deviceToken != nil else { return nil }
        let query = [URLQueryItem(name: "sessionId", value: entry.id)]
        let results = try await personalResults(query: query, session: session, on: track)
        let history = try await supplementalHistory(in: results, query: query, session: session, on: track)
        try Task.checkCancellation()
        guard try savedSession(on: track)?.matchesAuthorization(session) == true else { return nil }
        let roster = try ActivityBoxRaceParser.roster(in: results.data, history: history, raceID: entry.id)
        guard roster != entry.roster else { return nil }
        return ActivityBoxProtocolEntry(race: entry.race, roster: roster)
    }

    private func supplementalHistory(in results: (data: Data, isHistory: Bool), query: [URLQueryItem],
                                     session: ActivityBoxSession, on track: RaceTrack) async throws -> Data? {
        guard !results.isHistory, try savedSession(on: track)?.matchesAuthorization(session) == true else { return nil }
        return try? await readWithCurrentRoutes("activity-history.details", on: track, query: query, retry: false)?.data
    }

    private func personalResults(query: [URLQueryItem], session: ActivityBoxSession, on track: RaceTrack) async throws
        -> (data: Data, isHistory: Bool) {
        let primary: Result<Data, Error>
        do {
            let data = try await get("racestatistics.session", session: session, on: track, query: query)
            if ActivityBoxRaceParser.hasParticipants(data) { return (data, false) }
            primary = .success(data)
        } catch let error as HTTPResponseError where error.status == 401 || error.status == 403 {
            throw error
        } catch {
            primary = .failure(error)
        }
        try Task.checkCancellation()
        if try savedSession(on: track)?.matchesAuthorization(session) == true,
           let fallback = try? await readWithCurrentRoutes("activity-history.details", on: track, query: query, retry: false),
           ActivityBoxRaceParser.hasParticipants(fallback.data) {
            return (fallback.data, true)
        }
        try Task.checkCancellation()
        return (try primary.get(), false)
    }

    func signOut(on track: RaceTrack) throws {
        guard !signingIn.contains(track) else { throw ActivityBoxAccountError.busy }
        try clearAuthorization(on: track)
        renewals.removeValue(forKey: track)?.task.cancel()
        raceLicenseDebug[track] = nil
        pending[track] = nil
    }

    private func clearAuthorization(on track: RaceTrack) throws {
        try keychain.remove(for: track)
        historicalRankings = HistoricalRankingCache()
        try? profileCache.remove(for: track)
        portraits.removeAllObjects()
    }

    private func savedSession(on track: RaceTrack) throws -> ActivityBoxSession? {
        guard let data = try keychain.load(for: track) else { return nil }
        return try JSONDecoder().decode(ActivityBoxSession.self, from: data)
    }

    private func profileAction(for session: ActivityBoxSession) -> String {
        session.routes["person.profileV2"] != nil ? "person.profileV2" : "person.profile"
    }

    private func get(_ action: String, session: ActivityBoxSession, on track: RaceTrack, query: [URLQueryItem] = [],
                     accept: String = "application/json", retry: Bool = true) async throws -> Data {
        guard let current = try savedSession(on: track) else { throw ActivityBoxAccountError.signInRequired }
        guard current.matchesAuthorization(session) else { throw CancellationError() }
        let active = current.matchesTokens(session) ? session : current
        do {
            return try await performRead(action, session: active, query: query, accept: accept, retry: retry)
        } catch let error as HTTPResponseError where error.status == 401 {
            let renewed = try await renewAuthorization(active, on: track)
            try Task.checkCancellation()
            return try await performRead(action, session: renewed, query: query, accept: accept, retry: retry)
        }
    }

    private func performRead(_ action: String, session: ActivityBoxSession, query: [URLQueryItem], accept: String,
                             retry: Bool) async throws -> Data {
        let request = try session.request(action, method: "GET", query: query, accept: accept, timeout: retry ? 15 : 6)
        return try await http.data(for: request, retry: retry)
    }

    func publishedPilotRecords(on track: RaceTrack, during windows: [ClosedRange<Date>], raceID: String?) async throws -> [ActivityBoxPilotRanking] {
        guard !windows.isEmpty, let session = try savedSession(on: track), session.deviceToken != nil,
              let response = try await readWithCurrentRoutes("ranking.settingsV2", on: track, retry: false) else { return [] }
        let settings = try JSONDecoder().decode(RankingSettings.self, from: response.data)
        let resourceID = try await rankingResourceID(on: track, raceID: raceID)
        guard let queries = settings.resource(matching: resourceID)?.rankingQueries, queries.count <= 8 else { return [] }
        var matches: Set<ActivityBoxPilotRanking> = []
        for (query, dates) in queries.flatMap({ query in windows.map { (query, $0) } }) {
            guard !Task.isCancelled, try savedSession(on: track)?.matchesAuthorization(session) == true else { throw CancellationError() }
            let key = session.authorizationID.map { HistoricalRankingCache.Key(track: track, authorization: $0, query: query, dates: dates) }
            if let records = await bothOrders(on: track, query: query, dates: dates, cacheKey: key) { matches.formUnion(records) }
        }
        guard try savedSession(on: track)?.matchesAuthorization(session) == true else { throw CancellationError() }
        return Array(matches)
    }

    private func rankingResourceID(on track: RaceTrack, raceID: String?) async throws -> String? {
        guard let raceID else { return nil }
        let query = [URLQueryItem(name: "sessionId", value: raceID)]
        guard let data = try? await readWithCurrentRoutes("activity-history.details", on: track, query: query, retry: false)?.data,
              let race = try? JSONDecoder().decode(RankingSettings.RaceResource.self, from: data), race.id == raceID else { return nil }
        return race.resourceId?.value
    }
}

extension ActivityBoxAccountClient {
    func probePilotProfile(in race: ActivityBoxRaceSummary, on track: RaceTrack, result: DriverResult,
                           observedRaces: [ActivityBoxObservedRace], archive: any RaceArchive) async throws -> String {
        guard let saved = try savedSession(on: track), saved.deviceToken != nil else {
            throw ActivityBoxAccountError.signInRequired
        }
        let session = (try? await ActivityBoxBootstrap(http: http).refreshRoutes(for: saved)) ?? saved
        try Task.checkCancellation()
        let account = try? cachedAccount(on: track)
        let context = ActivityBoxProfileProbe.Context(track: track, owner: account?.profile, observedRaces: observedRaces, archive: archive)
        let report = try await ActivityBoxProfileProbe.report(race: race, result: result, context: context) { action, query in
            guard try await self.savedSession(on: track)?.matchesAuthorization(saved) == true else { throw CancellationError() }
            return try await self.get(action, session: session, on: track, query: query, retry: false)
        }
        try Task.checkCancellation()
        guard try savedSession(on: track)?.matchesAuthorization(saved) == true else { throw ActivityBoxAccountError.signInRequired }
        return report
    }
}

extension ActivityBoxAccountClient {
    private struct Login: Encodable { let userInput: String }
    private struct Confirmation: Decodable {
        let loggedIn: Bool
        let tag: String?

        private enum CodingKeys: String, CodingKey { case loggedIn, tag }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            loggedIn = try values.decode(Bool.self, forKey: .loggedIn)
            tag = try? values.decode(String.self, forKey: .tag)
        }
    }

    private struct RaceLicenseStatus: Decodable {
        let hasPerson: Bool
        let tag: String?
    }
    private struct ProfileEmail: Decodable {
        let personId: String?
        let addresses: [String]

        private enum CodingKeys: String, CodingKey {
            case personId, legacyPersonId = "PersonId"
            case email, emailAddress, legacyEmail = "Email", legacyEmailAddress = "EmailAddress"
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let personKeys: [CodingKeys] = [.personId, .legacyPersonId]
            personId = personKeys.lazy.compactMap { key in
                (try? values.decode(ActivityBoxPilotIdentity.PersonID.self, forKey: key))?.value
            }.first
            let emailKeys: [CodingKeys] = [.email, .emailAddress, .legacyEmail, .legacyEmailAddress]
            addresses = emailKeys.compactMap { try? values.decode(String.self, forKey: $0) }
        }
    }
    private struct PendingLogin {
        let session: ActivityBoxSession
        let email: String
    }

    private struct SavedSignInCode: Codable {
        let code: String?
        let confirmedAt: Date
    }

    func suggestedSignInEmail(for track: RaceTrack) async -> String? {
        if let latest = (try? savedSignInCodes(on: track))?.max(by: { $0.value.confirmedAt < $1.value.confirmedAt }) {
            return latest.key
        }
        let otherSessions = RaceTrack.allCases.compactMap { candidate -> (RaceTrack, ActivityBoxSession)? in
            guard candidate != track, let session = try? savedSession(on: candidate), session.deviceToken != nil else { return nil }
            return (candidate, session)
        }
        let addresses = otherSessions.compactMap { $0.1.signInAddress }
        if let latest = addresses.max(by: { ($0.verifiedAt ?? .distantPast) < ($1.verifiedAt ?? .distantPast) }) {
            return latest.email
        }

        for (candidate, session) in otherSessions {
            guard !Task.isCancelled else { return nil }
            if let email = await recoverSignInEmail(session: session, on: candidate) {
                return email
            }
        }
        return nil
    }

    func savedSignInCode(for email: String, on track: RaceTrack) -> String? {
        guard let address = Self.normalizedEmail(email) else { return nil }
        return (try? savedSignInCodes(on: track))?[address]?.code
    }

    private func raceLicenseSignInCode(for session: ActivityBoxSession, on track: RaceTrack) -> String? {
        guard session.raceLicenseQR != nil, let address = session.signInAddress, address.verifiedAt != nil else { return nil }
        return savedSignInCode(for: address.email, on: track)
    }

    func forgetSignInCode(for email: String, on track: RaceTrack) throws {
        guard let address = Self.normalizedEmail(email) else { throw ActivityBoxAccountError.invalidEmail }
        guard renewals[track] == nil, !signingIn.contains(track) else { throw ActivityBoxAccountError.busy }
        var codes = try savedSignInCodes(on: track)
        guard codes.removeValue(forKey: address) != nil else { return }
        if codes.isEmpty {
            try signInCodeStore.remove(for: track)
        } else {
            try signInCodeStore.save(JSONEncoder().encode(codes), for: track)
        }
    }

    private func savedSignInCodes(on track: RaceTrack) throws -> [String: SavedSignInCode] {
        guard let data = try signInCodeStore.load(for: track) else { return [:] }
        return try JSONDecoder().decode([String: SavedSignInCode].self, from: data)
    }

    private func saveSignInCode(_ code: String, for email: String, on track: RaceTrack) throws {
        var codes = try savedSignInCodes(on: track)
        codes[email] = SavedSignInCode(code: code, confirmedAt: .now)
        try signInCodeStore.save(JSONEncoder().encode(codes), for: track)
    }

    func needsSignInEmail(on track: RaceTrack) throws -> Bool {
        guard let session = try savedSession(on: track), session.deviceToken != nil else { return false }
        return session.signInAddress == nil
    }

    func rememberSignInEmail(_ email: String, on track: RaceTrack) throws {
        guard let address = Self.normalizedEmail(email) else { throw ActivityBoxAccountError.invalidEmail }
        guard var session = try savedSession(on: track), session.deviceToken != nil else { throw ActivityBoxAccountError.signInRequired }
        guard session.signInAddress == nil else { return }
        session.signInAddress = .init(email: address, verifiedAt: nil)
        try keychain.save(JSONEncoder().encode(session), for: track)
    }

    func requestCode(email: String, device: ActivityBoxDeviceKind, on track: RaceTrack) async throws {
        guard let address = Self.normalizedEmail(email) else { throw ActivityBoxAccountError.invalidEmail }
        guard renewals[track] == nil, signingIn.insert(track).inserted else { throw ActivityBoxAccountError.busy }
        defer { signingIn.remove(track) }
        let session = try await ActivityBoxBootstrap(http: http).start(on: track, device: device)
        let request = try session.request("login.basicLogin", method: "POST", query: [.init(name: "locale", value: "ru")],
                                          body: JSONEncoder().encode(Login(userInput: address)))
        let data = try await http.data(for: request, retry: false)
        guard try !JSONDecoder().decode(Confirmation.self, from: data).loggedIn else { throw ActivityBoxAccountError.unavailable }
        pending[track] = PendingLogin(session: session, email: address)
    }

    func confirm(code: String, on track: RaceTrack) async throws {
        let input = try Self.normalizedCode(code)
        guard renewals[track] == nil, signingIn.insert(track).inserted else { throw ActivityBoxAccountError.busy }
        defer { signingIn.remove(track) }
        guard let login = pending[track] else { throw ActivityBoxAccountError.codeRequired }
        try await finishSignIn(code: input, login: login, on: track)
    }

    func signIn(withSavedCode code: String, email: String, device: ActivityBoxDeviceKind, on track: RaceTrack) async throws {
        guard let address = Self.normalizedEmail(email) else { throw ActivityBoxAccountError.invalidEmail }
        let input = try Self.normalizedCode(code)
        guard savedSignInCode(for: address, on: track) == input else { throw ActivityBoxAccountError.codeRequired }
        guard renewals[track] == nil, signingIn.insert(track).inserted else { throw ActivityBoxAccountError.busy }
        defer { signingIn.remove(track) }
        let session = try await ActivityBoxBootstrap(http: http).start(on: track, device: device)
        try await finishSignIn(code: input, login: PendingLogin(session: session, email: address), on: track)
    }

    private struct Renewal {
        let id: UUID
        let task: Task<ActivityBoxSession, Error>
    }

    private func renewAuthorization(_ rejected: ActivityBoxSession, on track: RaceTrack) async throws -> ActivityBoxSession {
        try Task.checkCancellation()
        guard let current = try savedSession(on: track) else { throw ActivityBoxAccountError.signInRequired }
        guard current.matchesAuthorization(rejected) else { throw CancellationError() }
        if !current.matchesTokens(rejected) { return current }
        if let renewal = renewals[track] { return try await renewal.task.value }
        // Only interactive reads should start a shared login outside the refresh budget.
        guard HTTPRequestBudget.current == nil else { throw ActivityBoxAccountError.signInRequired }
        guard !signingIn.contains(track) else { throw ActivityBoxAccountError.busy }
        guard let email = current.signInAddress?.email, let code = try savedSignInCodes(on: track)[email]?.code else {
            try clearAuthorization(on: track)
            throw ActivityBoxAccountError.signInRequired
        }

        let id = UUID()
        let task = Task {
            defer { if renewals[track]?.id == id { renewals[track] = nil } }
            let session = try await ActivityBoxBootstrap(http: http).start(on: track, device: current.deviceKind ?? .phone)
            try Task.checkCancellation()
            do {
                return try await finishSignIn(code: code, login: PendingLogin(session: session, email: email), on: track, renewing: current)
            } catch ActivityBoxAccountError.invalidCode {
                try Task.checkCancellation()
                var codes = try savedSignInCodes(on: track)
                codes[email] = SavedSignInCode(code: nil, confirmedAt: .now)
                try signInCodeStore.save(JSONEncoder().encode(codes), for: track)
                try clearAuthorization(on: track)
                throw ActivityBoxAccountError.signInRequired
            }
        }
        renewals[track] = Renewal(id: id, task: task)
        return try await task.value
    }

    @discardableResult
    private func finishSignIn(code: String, login: PendingLogin, on track: RaceTrack, renewing: ActivityBoxSession? = nil)
        async throws -> ActivityBoxSession {
        var session = login.session
        let request = try session.request("login.basicLogin", method: "POST", query: [.init(name: "defaultTemplate", value: "true")],
                                          body: JSONEncoder().encode(Login(userInput: code)))
        let step = "login.basicLogin (confirmation)"
        do {
            let data = try await http.data(for: request, retry: false)
            raceLicenseDebug[track] = [step: Self.raceLicenseResponseShape(data)]
            let confirmation = try JSONDecoder().decode(Confirmation.self, from: data)
            guard confirmation.loggedIn else { throw ActivityBoxAccountError.invalidCode }
            try Task.checkCancellation()
            session.authorizationID = renewing?.authorizationID ?? UUID()
            session.tokenGeneration = UUID()
            session.signInAddress = .init(email: login.email, verifiedAt: .now)
            if let tag = confirmation.tag, ActivityBoxSession.validRaceLicenseTag(tag) { session.raceLicenseTag = tag }
            try keychain.save(JSONEncoder().encode(session), for: track)
            try? saveSignInCode(code, for: login.email, on: track)
            if renewing == nil {
                try? profileCache.remove(for: track)
                portraits.removeAllObjects()
            }
            pending[track] = nil
            return session
        } catch let error as HTTPResponseError where error.status == 401 ||
            (renewing == nil && [400, 403, 404].contains(error.status ?? 0)) {
            raceLicenseDebug[track, default: [:]][step] = Self.raceLicenseError(error)
            throw ActivityBoxAccountError.invalidCode
        } catch {
            if !(error is DecodingError) && !(error is ActivityBoxAccountError) {
                raceLicenseDebug[track, default: [:]][step] = Self.raceLicenseError(error)
            }
            throw error
        }
    }

    private func recoverSignInEmail(session: ActivityBoxSession, on track: RaceTrack) async -> String? {
        for action in ["person.profileV2", "person.profile"] {
            guard !Task.isCancelled else { return nil }
            let data: Data?
            if session.routes[action] == nil {
                data = try? await readWithCurrentRoutes(action, on: track, retry: false)?.data
            } else {
                data = try? await get(action, session: session, on: track, retry: false)
            }
            if let data, let email = rememberProfileEmail(from: data, session: session, on: track) { return email }
        }
        return nil
    }

    private func recoverRaceLicense(on track: RaceTrack, sessionKey: Data) async {
        guard !Task.isCancelled, let saved = try? savedSession(on: track), saved.profileCacheKey == sessionKey,
              saved.raceLicenseQR == nil else { return }
        let step = "person.hasPerson"
        let response: Data
        do {
            guard let result = try await readWithCurrentRoutes(step, on: track, retry: false) else {
                raceLicenseDebug[track, default: [:]][step] = "no response for the current session"
                return
            }
            response = result.data
        } catch {
            raceLicenseDebug[track, default: [:]][step] = Self.raceLicenseError(error)
            return
        }
        let shape = Self.raceLicenseResponseShape(response)
        raceLicenseDebug[track, default: [:]][step] = shape
        guard let status = try? JSONDecoder().decode(RaceLicenseStatus.self, from: response) else {
            raceLicenseDebug[track, default: [:]][step] = shape + " · expected response did not decode"
            return
        }
        guard status.hasPerson, let tag = status.tag, ActivityBoxSession.validRaceLicenseTag(tag),
              !Task.isCancelled, var current = try? savedSession(on: track), current.profileCacheKey == sessionKey,
              current.raceLicenseQR == nil else { return }
        current.raceLicenseTag = tag
        do {
            try keychain.save(JSONEncoder().encode(current), for: track)
            raceLicenseDebug[track, default: [:]][step] = shape + " · QR tag saved"
        } catch {
            raceLicenseDebug[track, default: [:]][step] = shape + " · QR tag could not be saved"
        }
    }

    private static func raceLicenseResponseShape(_ data: Data) -> String {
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

    private static func raceLicenseError(_ error: any Error) -> String {
        if let status = (error as? HTTPResponseError)?.status { return "HTTP \(status)" }
        if let urlError = error as? URLError { return "network error \(urlError.code.rawValue)" }
        if error is CancellationError { return "cancelled" }
        return "request unavailable (check route catalogue)"
    }

    private func rememberProfileEmail(from data: Data, session: ActivityBoxSession, on track: RaceTrack) -> String? {
        guard !Task.isCancelled, let key = session.profileCacheKey, var current = try? savedSession(on: track),
              current.profileCacheKey == key else { return nil }
        if let saved = current.signInAddress { return saved.email }
        guard let profile = try? JSONDecoder().decode(ProfileEmail.self, from: data),
              profile.personId != nil, let email = profile.addresses.lazy.compactMap(Self.normalizedEmail).first else { return nil }
        current.signInAddress = .init(email: email, verifiedAt: nil)
        try? keychain.save(JSONEncoder().encode(current), for: track)
        return email
    }

    private static func normalizedEmail(_ email: String) -> String? {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard address.count <= 254, address.range(of: #"\A[^\s@]+@[^\s@]+\.[^\s@]+\z"#, options: .regularExpression) != nil else { return nil }
        return address
    }

    private static func normalizedCode(_ code: String) throws -> String {
        let input = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard input.range(of: #"\A[a-z0-9]{4,32}\z"#, options: .regularExpression) != nil else {
            throw ActivityBoxAccountError.invalidCode
        }
        return input
    }
}

extension ActivityBoxAccountClient {
    func updateProfile(_ change: ActivityBoxProfileChange, owner: String, on track: RaceTrack) async throws {
        guard let session = try savedSession(on: track) else { throw ActivityBoxAccountError.signInRequired }
        let profileData = try await get(profileAction(for: session), session: session, on: track)
        let profile = try JSONDecoder().decode(ActivityBoxProfile.self, from: profileData)
        guard profile.personId == owner, profile.allowEdit == true,
              let current = try savedSession(on: track), current.matchesAuthorization(session) else {
            throw ActivityBoxAccountError.unavailable
        }
        let active: ActivityBoxSession
        if current.routes["person.setProfile"] == nil || current.routes["person.setPicture"] == nil {
            active = try await ActivityBoxBootstrap(http: http).refreshRoutes(for: current)
        } else {
            active = current
        }
        let request = try active.profileRequest(change)
        try Task.checkCancellation()
        guard try savedSession(on: track)?.matchesTokens(active) == true else { throw CancellationError() }
        let response = try await http.data(for: request, retry: false)
        guard try savedSession(on: track)?.matchesAuthorization(active) == true else { throw CancellationError() }
        if (try? JSONDecoder().decode(Bool.self, from: response)) == false { throw ActivityBoxAccountError.unavailable }
        switch change {
        case .fields:
            try? profileCache.remove(for: track)
        case .photo(let photo):
            portraits.setObject(photo as NSData, forKey: "\(track.rawValue):\(owner)" as NSString, cost: photo.count)
        }
    }
}

extension ActivityBoxAccountClient {
    // One settings read and three rankings share the same cutoff and background request budget.
    func indexRankings(on track: RaceTrack, plan: PilotIndexPlan) async throws -> [ActivityBoxPilotRanking]? {
        guard let session = try savedSession(on: track), let query = try await rankingQuery(on: track) else { return nil }
        let now = Date.now
        // Day offsets are relative to one cutoff so adjacent periods have no gaps.
        let requests: [(daysAgo: ClosedRange<Int>, order: RankingOrder)] = switch plan {
        case .weeklyLaps: [(0...7, .lapTime), (7...14, .lapTime), (0...7, .points)]
        case .shortPeriods: [(0...4, .points), (4...9, .points), (9...14, .points)]
        case .weeklyPoints: [(0...7, .lapTime), (0...7, .points), (7...14, .points)]
        }
        var records: Set<ActivityBoxPilotRanking>?
        for request in requests {
            try Task.checkCancellation()
            guard try savedSession(on: track)?.matchesAuthorization(session) == true else { throw CancellationError() }
            let start = now.addingTimeInterval(-Double(request.daysAgo.upperBound * 86_400))
            let end = now.addingTimeInterval(-Double(request.daysAgo.lowerBound * 86_400))
            if let rows = try? await rankingRecords(on: track, query: query, dates: start...end, sorting: request.order, retry: false) {
                records = (records ?? []).union(rows)
            }
        }
        try Task.checkCancellation()
        guard try savedSession(on: track)?.matchesAuthorization(session) == true else { throw CancellationError() }
        return records.map(Array.init)
    }

    func pilotRankings(on track: RaceTrack, period: TimingPeriod?) async throws -> [ActivityBoxPilotRanking]? {
        guard let query = try await rankingQuery(on: track) else { return nil }
        let now = Date.now
        let dates = period.map { now.addingTimeInterval(-Double($0.days * 86_400))...now }
        return try await rankingRecords(on: track, query: query, dates: dates)
    }

    func racePortraits(on track: RaceTrack, startedAt: Date) async -> ActivityBoxRacePortraits? {
        guard let query = try? await rankingQuery(on: track) else { return nil }
        let window = ActivityBoxRacePortraits.window(around: startedAt)
        let earlierWindow = ActivityBoxRankingTime.earlier(window)
        async let current = bothOrders(on: track, query: query, dates: window)
        async let earlier = bothOrders(on: track, query: query, dates: earlierWindow)
        let (normal, shifted) = await (current, earlier)
        guard !Task.isCancelled, normal != nil || shifted != nil else { return nil }
        return ActivityBoxRacePortraits(track: track, startedAt: startedAt, records: (normal ?? []) + (shifted ?? []),
                                       windows: [window, earlierWindow])
    }

    func pilotDirectory(on track: RaceTrack) async throws -> ActivityBoxPilotDirectory? {
        guard let session = try savedSession(on: track), session.deviceToken != nil else { return nil }
        async let history = try? recentRaces(on: track)
        let query = try? await rankingQuery(on: track)
        let (rankings, additional) = await directoryRecords(on: track, query: query)
        let races = await history
        try Task.checkCancellation()
        guard try savedSession(on: track)?.matchesAuthorization(session) == true else { return nil }
        guard rankings != nil || additional != nil || races != nil else { throw ActivityBoxAccountError.unavailable }
        return ActivityBoxPilotDirectory(rankings: rankings, otherRecords: additional, races: races)
    }

    private func bothOrders(on track: RaceTrack, query: [URLQueryItem], dates: ClosedRange<Date>,
                            cacheKey: HistoricalRankingCache.Key? = nil) async -> [ActivityBoxPilotRanking]? {
        if let cacheKey, let rows = historicalRankings.records(for: cacheKey) { return rows }
        async let laps = try? rankingRecords(on: track, query: query, dates: dates, retry: false)
        async let points = try? rankingRecords(on: track, query: query, dates: dates, sorting: .points, retry: false)
        let (first, second) = await (laps, points)
        guard first != nil || second != nil else { return nil }
        let rows = (first ?? []) + (second ?? [])
        if let cacheKey, first != nil, second != nil, !Task.isCancelled,
           (try? savedSession(on: track)?.authorizationID) == cacheKey.authorization {
            historicalRankings.save(rows, for: cacheKey)
        }
        return rows
    }

    private struct DirectoryRequest: Sendable {
        let dates: ClosedRange<Date>?
        let order: RankingOrder
        let ranking: ActivityBoxRankingWindow?
    }

    private func directoryRecords(on track: RaceTrack, query: [URLQueryItem]?) async
        -> (ActivityBoxPilotSearchRecords?, [ActivityBoxPilotRanking]?) {
        guard let query else { return (nil, nil) }
        let now = Date.now
        let yesterday = now.addingTimeInterval(-86_400)
        let windows = ActivityBoxRankingWindow.allCases
        var requests = windows.map { DirectoryRequest(dates: $0.dates(at: now), order: .lapTime, ranking: $0) }
        // Supplemental requests only contribute identities, never lap rankings.
        requests += windows.map { DirectoryRequest(dates: $0.dates(at: now), order: .points, ranking: nil) }
        for dates in [yesterday...now, now.addingTimeInterval(-7 * 86_400)...yesterday] {
            requests.append(DirectoryRequest(dates: dates, order: .lapTime, ranking: nil))
            requests.append(DirectoryRequest(dates: dates, order: .points, ranking: nil))
        }
        var rankings: [ActivityBoxRankingWindow: [ActivityBoxPilotRanking]] = [:]
        var additional: Set<ActivityBoxPilotRanking>?
        await withTaskGroup(of: (ActivityBoxRankingWindow?, [ActivityBoxPilotRanking]?).self) { tasks in
            var pending = requests.makeIterator()
            let load: @Sendable (DirectoryRequest) async -> (ActivityBoxRankingWindow?, [ActivityBoxPilotRanking]?) = { job in
                let rows = try? await self.rankingRecords(on: track, query: query, dates: job.dates,
                                                         sorting: job.order, retry: job.ranking != nil)
                return (job.ranking, rows)
            }
            for _ in 0..<4 {
                if let job = pending.next() { tasks.addTask { await load(job) } }
            }
            while let (window, rows) = await tasks.next() {
                if let window { rankings[window] = rows }
                else if let rows { additional = (additional ?? []).union(rows) }
                if !Task.isCancelled, let job = pending.next() { tasks.addTask { await load(job) } }
            }
        }
        return (rankings.isEmpty ? nil : ActivityBoxPilotSearchRecords(records: rankings), additional.map(Array.init))
    }

    private func rankingQuery(on track: RaceTrack) async throws -> [URLQueryItem]? {
        guard let response = try await readWithCurrentRoutes("ranking.settingsV2", on: track) else { return nil }
        let settings = try JSONDecoder().decode(RankingSettings.self, from: response.data)
        guard let resource = settings.resources.first, !resource.id.isEmpty else { throw ActivityBoxAccountError.unavailable }
        var query = [URLQueryItem(name: "rscId", value: resource.id)]
        if let group = resource.scoregroups?.first {
            query.append(URLQueryItem(name: "scgId", value: group.id))
        }
        return query
    }

    private func rankingRecords(
        on track: RaceTrack, query base: [URLQueryItem]?, dates: ClosedRange<Date>?, sorting: RankingOrder = .lapTime, retry: Bool = true
    ) async throws -> [ActivityBoxPilotRanking]? {
        guard let base else { return nil }
        let query = base + [URLQueryItem(name: "sorting", value: sorting.rawValue)] + (dates.map(Self.rankingDateParameters) ?? [])
        guard let ranking = try await readWithCurrentRoutes("ranking.recordsV2", on: track, query: query, retry: retry) else { return nil }
        return try JSONDecoder().decode([ActivityBoxPilotRanking].self, from: ranking.data)
    }

    private enum RankingOrder: String {
        case lapTime = "0"
        case points = "1"
    }
}
