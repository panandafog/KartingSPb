import KartingCore
import SwiftUI

struct AppServices: Sendable {
    let archive: any RaceArchive
    let primoResults: @Sendable () async throws -> PrimoPublicResults
    let pilots: any PilotCatalog
    let liveTiming: any LiveTimingSource
    var archiveBoard: (any LiveTimingSource)?
    let primoLiveDetails: any PrimoLiveDetailsSource
    let activityBoxLiveTiming: any LiveTimingSource
    let activityBox: any ActivityBoxAccessChecking
    let activityBoxAccounts: any ActivityBoxAccounts
    let activityBoxKartObservations: any ActivityBoxKartObservations
    let activityBoxObservedRaces: any ActivityBoxObservedRaces

    let clearLocalData: @Sendable () async throws -> Void

    static var live: Self {
        let http = URLSessionHTTPTransport()
        let publicArchive = PublicArchiveTransport(upstream: http)
        let webSocket = URLSessionWebSocketTransport()
        let liveTiming = LiveTimingClient(http: http, webSocket: webSocket)
        let activityBoxHTTP = URLSessionHTTPTransport.privateRequests()
        let activityBoxAccounts = ActivityBoxAccountClient(http: activityBoxHTTP)
        let kartLaps = ActivityBoxKartLapStore()
        let raceArchive = ActivityBoxLiveArchiveStore()
        return Self(
            archive: RaceArchiveRepository(http: publicArchive),
            primoResults: { try await PrimoRecords(http: http).results() },
            pilots: TimingProfiles(http: publicArchive),
            liveTiming: liveTiming,
            archiveBoard: LiveTimingClient(http: http, webSocket: webSocket, useArchiveForDrive: true),
            primoLiveDetails: PrimoLiveDetailsClient(http: http),
            activityBoxLiveTiming: ActivityBoxLiveTimingSource(
                accounts: activityBoxAccounts, webSocket: webSocket, fallback: liveTiming, kartLaps: kartLaps, raceArchive: raceArchive
            ),
            activityBox: ActivityBoxAccessClient(http: activityBoxHTTP),
            activityBoxAccounts: activityBoxAccounts,
            activityBoxKartObservations: kartLaps,
            activityBoxObservedRaces: raceArchive,
            clearLocalData: {
                try await activityBoxAccounts.clearLocalData()
                try await kartLaps.clearLocalData()
                try await raceArchive.clearLocalData()
                URLCache.shared.removeAllCachedResponses()
                for cookie in HTTPCookieStorage.shared.cookies ?? [] {
                    HTTPCookieStorage.shared.deleteCookie(cookie)
                }
            }
        )
    }
}

private struct AppServicesKey: EnvironmentKey {
    static let defaultValue = AppServices.live
}

private struct ArchiveAPIKey: EnvironmentKey {
    static let defaultValue = ArchiveAPI.activityBox
}

extension EnvironmentValues {
    var appServices: AppServices {
        get { self[AppServicesKey.self] }
        set { self[AppServicesKey.self] = newValue }
    }

    var archiveAPI: ArchiveAPI {
        get { self[ArchiveAPIKey.self] }
        set { self[ArchiveAPIKey.self] = newValue }
    }
}

extension AppServices {
    @MainActor
    func refreshPilotIndex(on track: RaceTrack, library: PilotLibrary) async {
        guard library.hasActivityBoxSession(on: track) else { return }
        let owner = library.account(on: track)?.id
        await library.indexSchedule.run(on: track) { processed, plan in
            guard let batch = await pilotIndexBatch(on: track, excluding: processed, plan: plan),
                  !Task.isCancelled, library.hasActivityBoxSession(on: track),
                  library.account(on: track)?.id == owner else { return nil }
            library.rememberConfirmed(batch.links, on: track)
            library.indexResults(on: track, archive: batch.archive, rankings: batch.rankings)
            return batch.races
        }
    }

    private struct PilotIndexBatch: Sendable {
        var races: [String] = []
        var links: [PilotLink] = []
        var archive: [PilotResultIndex.Result] = []
        var rankings: [ActivityBoxPilotRanking] = []
    }

    static func indexRaces(_ history: [ActivityBoxRaceSummary], excluding processed: Set<String>) -> [ActivityBoxRaceSummary] {
        var seen = Set<String>()
        let recent = history.filter { $0.startedAt != nil && seen.insert($0.id).inserted }
            .sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }.prefix(10)
        return Array(recent.filter { !processed.contains($0.id) }.prefix(2))
    }

    private func pilotIndexBatch(on track: RaceTrack, excluding processed: Set<String>, plan: PilotIndexPlan) async -> PilotIndexBatch? {
        guard let history = try? await activityBoxAccounts.recentRaces(on: track) else { return nil }
        var batch = PilotIndexBatch()
        let rankings = try? await activityBoxAccounts.indexRankings(on: track, plan: plan)
        batch.rankings = rankings ?? []
        for race in Self.indexRaces(history, excluding: processed) {
            guard !Task.isCancelled else { return nil }
            guard let start = race.startedAt,
                  let details = try? await RaceDestination.activityBox(track, race).results(using: self) else { continue }
            let evidence = await RacePilotEvidence.load(details, start: start, raceID: race.id, services: self)
            batch.rankings += evidence.records
            guard !evidence.pilots.isEmpty else { continue }
            let references = Set(evidence.pilots.values.map(\.reference))
            batch.links += evidence.verifiedLinks(in: details.drivers, for: references)
            batch.archive += evidence.archiveResults(in: details, start: start)
            if !evidence.rankingFailed { batch.races.append(race.id) }
        }
        return rankings != nil || !batch.archive.isEmpty || !batch.links.isEmpty ? batch : nil
    }
}

/// Bounded, process-local snapshots. Reading never extends the lifetime.
struct TabCache<Key: Hashable, Value> {
    private var entries: [Key: (value: Value, expires: ContinuousClock.Instant)] = [:]
    private let lifetime: Duration
    private let limit: Int

    init(seconds: Int, limit: Int = 8) {
        lifetime = .seconds(seconds)
        self.limit = limit
    }

    func value(for key: Key, now: ContinuousClock.Instant = .now) -> Value? {
        guard let item = entries[key], now < item.expires else { return nil }
        return item.value
    }

    mutating func save(_ value: Value, for key: Key, now: ContinuousClock.Instant = .now) {
        entries = entries.filter { now < $0.value.expires }
        entries[key] = (value, now + lifetime)
        if entries.count > limit, let oldest = entries.min(by: { $0.value.expires < $1.value.expires }) {
            entries[oldest.key] = nil
        }
    }

    mutating func remove(_ key: Key) { entries[key] = nil }
}

@MainActor @Observable
final class TabSnapshots {
    // One preview per club. These never suppress a network request.
    @ObservationIgnored var profiles: [RaceTrack: (reference: TimingProfileReference, profile: TimingProfile)] = [:]
    @ObservationIgnored var races: [RaceTrack: [HeatSummary]] = [:]
    @ObservationIgnored var hours = TabCache<RaceTrack, ClubDashboardItem.Schedule>(seconds: 1800)
    @ObservationIgnored var pilots = TabCache<TimingRankingScope, [PilotRanking]>(seconds: 300)
    @ObservationIgnored var boxPilots = TabCache<TimingRankingScope, [ActivityBoxPilotRanking]>(seconds: 300)
    @ObservationIgnored var karts = TabCache<TimingRankingScope, [KartRanking]>(seconds: 300)
    @ObservationIgnored var boxProfiles: [RaceTrack: ActivityBoxProfile] = [:]
    @ObservationIgnored var history: [RaceTrack: (id: String, races: [ActivityBoxRaceSummary])] = [:]

    func savedRaces(on track: RaceTrack, personID: String?) -> [ActivityBoxRaceSummary]? {
        guard let personID, let saved = history[track], saved.id == personID else { return nil }
        return saved.races
    }

    @ObservationIgnored var primo = TabCache<RaceTrack, PrimoPublicResults>(seconds: 300)
}
