import SwiftUI

struct AppServices: Sendable {
    let archive: any RaceArchive
    let primoResults: @Sendable () async throws -> PrimoPublicResults
    let pilots: any PilotCatalog
    let liveTiming: any LiveTimingSource
    let primoLiveDetails: any PrimoLiveDetailsSource
    let activityBoxLiveTiming: any LiveTimingSource
    let activityBox: any ActivityBoxAccessChecking
    let activityBoxAccounts: any ActivityBoxAccounts
    let activityBoxKartObservations: any ActivityBoxKartObservations
    let activityBoxObservedRaces: any ActivityBoxObservedRaces

    static let live: Self = {
        let http = URLSessionHTTPTransport()
        let webSocket = URLSessionWebSocketTransport()
        let liveTiming = LiveTimingClient(http: http, webSocket: webSocket)
        let activityBoxHTTP = URLSessionHTTPTransport.privateRequests()
        let activityBoxAccounts = ActivityBoxAccountClient(http: activityBoxHTTP)
        let kartLaps = ActivityBoxKartLapStore()
        let raceArchive = ActivityBoxLiveArchiveStore()
        return Self(
            archive: RaceArchiveRepository(http: http),
            primoResults: { try await PrimoRecords(http: http).results() },
            pilots: TimingProfiles(http: http),
            liveTiming: liveTiming,
            primoLiveDetails: PrimoLiveDetailsClient(http: http),
            activityBoxLiveTiming: ActivityBoxLiveTimingSource(
                accounts: activityBoxAccounts, webSocket: webSocket, fallback: liveTiming, kartLaps: kartLaps, raceArchive: raceArchive
            ),
            activityBox: ActivityBoxAccessClient(http: activityBoxHTTP),
            activityBoxAccounts: activityBoxAccounts,
            activityBoxKartObservations: kartLaps,
            activityBoxObservedRaces: raceArchive
        )
    }()
}

private struct AppServicesKey: EnvironmentKey {
    static let defaultValue = AppServices.live
}

private struct ArchiveAPIKey: EnvironmentKey {
    static let defaultValue = ArchiveAPI.activityBox
}

private struct ShowsDataSourcesKey: EnvironmentKey {
    static let defaultValue = false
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

    var showsDataSources: Bool {
        get { self[ShowsDataSourcesKey.self] }
        set { self[ShowsDataSourcesKey.self] = newValue }
    }
}
