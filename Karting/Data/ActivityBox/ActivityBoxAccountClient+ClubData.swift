import KartingCore
import Foundation

extension ActivityBoxAccountClient {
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
        do {
            let result = try await Self.$timingRead.withValue(true) {
                try await readWithCurrentRoutes("livetiming.settings", on: track, retry: false)
            }
            guard let response = result else { throw ActivityBoxAccountError.signInRequired }
            try Task.checkCancellation()
            let endpoint = try ActivityBoxLiveEndpoint(settings: response.data, venue: response.venue)
            // A watch start can arrive after lock. Keep only the validated WSS address
            // and board subscription, with no login data or extension of Keychain access.
            timing.endpoints[track] = (endpoint, .now.addingTimeInterval(1800))
            if let watchCache, let entry = watchCache.read(track) {
                watchCache.prepare(entry.pilot, endpoint: endpoint)
            }
            return endpoint
        } catch ActivityBoxAccountError.storage {
            let preview = timing.watchPreview.map { $0.track == track && $0.expires > .now } ?? false
            guard timing.engineerTrack == track || preview else { throw ActivityBoxAccountError.storage }
            if let cached = timing.endpoints[track], cached.expires > .now { return cached.endpoint }
            guard let endpoint = watchCache?.read(track)?.endpoint else { throw ActivityBoxAccountError.storage }
            return endpoint
        }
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
        } catch let error as HTTPResponseError where ReadPolicy.action(status: error.status, authenticated: true) == .renewSession {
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
        await Self.$timingRead.withValue(true) {
            await livePortraits(on: track, startedAt: startedAt)
        }
    }

    private func livePortraits(on track: RaceTrack, startedAt: Date) async -> ActivityBoxRacePortraits? {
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
                if let window {
                    rankings[window] = rows
                } else if let rows {
                    additional = (additional ?? []).union(rows)
                }
                if !Task.isCancelled, let job = pending.next() { tasks.addTask { await load(job) } }
            }
        }
        return (rankings.isEmpty ? nil : ActivityBoxPilotSearchRecords(records: rankings), additional.map(Array.init))
    }

    private func rankingQuery(on track: RaceTrack) async throws -> [URLQueryItem]? {
        guard let response = try await readWithCurrentRoutes("ranking.settingsV2", on: track) else { return nil }
        let settings = try JSONDecoder().decode(RankingSettings.self, from: response.data)
        return try settings.defaultQuery()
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
