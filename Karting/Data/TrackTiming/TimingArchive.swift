import KartingCore
import Foundation

actor TimingArchive {
    private let http: any HTTPTransport
    private var pages = HistoryCache<ArchivePage>()
    private var protocols = HistoryCache<HeatDetails>()

    init(http: any HTTPTransport) {
        self.http = http
    }

    // Adjacent driver lookups often request the same old heats. Keep recent/live results uncached.
    private struct HistoryCache<Value> {
        private var entries: [URL: (expiry: ContinuousClock.Instant, value: Value)] = [:]

        func value(for url: URL) -> Value? {
            guard let entry = entries[url], entry.expiry > .now else { return nil }
            return entry.value
        }

        mutating func insert(_ value: Value, for url: URL, dated date: Date?) {
            guard let date, date.timeIntervalSinceNow < -3600 else { return }
            entries = entries.filter { $0.value.expiry > .now }
            if entries.count >= 32, let oldest = entries.min(by: { $0.value.expiry < $1.value.expiry }) {
                entries[oldest.key] = nil
            }
            entries[url] = (.now.advanced(by: .seconds(120)), value)
        }
    }

    func history(track: RaceTrack, before cursor: Int?) async throws -> ArchivePage {
        let url = TimingArchiveParser.historyURL(for: track, before: cursor)
        if let page = pages.value(for: url) { return page }
        let page = try TimingArchiveParser.parseHistory(await http.html(at: url), track: track, before: cursor)
        if let cursor, !page.days.isEmpty {
            pages.insert(page, for: url, dated: Date(timeIntervalSince1970: Double(cursor)))
        }
        return page
    }

    func pilotSearchPage(track: RaceTrack, before cursor: Int?) async throws -> (ArchivePage, [Pilot]) {
        let url = TimingArchiveParser.historyURL(for: track, before: cursor)
        let html = try await http.html(at: url)
        return (try TimingArchiveParser.parseHistory(html, track: track, before: cursor), TimingProfileParser.parseRecentPilots(html, url: url))
    }

    func results(track: RaceTrack, heatID: Int) async throws -> HeatDetails {
        let url = TimingRoutes.results(on: track, id: heatID)
        if let details = protocols.value(for: url) { return details }
        do {
            let page = try await http.html(at: url)
            let details = try TimingArchiveParser.parsePage(page, url: url)
            if !details.drivers.isEmpty, !details.lapDataUnavailable {
                protocols.insert(details, for: url, dated: details.startedAt)
            }
            return details
        } catch {
            guard Self.canSwitchFormat(error) else { throw error }
        }
        try Task.checkCancellation()
        let data = try await http.data(at: url, accept: "application/json")
        return try TimingArchiveParser.parseResults(data, url: url)
    }

    private static func canSwitchFormat(_ error: Error) -> Bool {
        ReadPolicy.canSwitchFormat(status: (error as? HTTPResponseError)?.status,
                                   malformed: error is ArchiveError || error is DecodingError)
    }

    func startTime(track: RaceTrack, heatID: Int) async throws -> Date? {
        let url = TimingRoutes.results(on: track, id: heatID)
        let data = try await http.data(at: url, accept: "application/json")
        return try TimingArchiveParser.parseStartTime(data, url: url)
    }

    func protocolPilots(track: RaceTrack, heatID: Int) async throws -> [Pilot] {
        let url = TimingRoutes.results(on: track, id: heatID)
        do {
            let data = try await http.data(at: url, accept: "application/json")
            return try TimingArchiveParser.parseProtocolPilots(data, url: url)
        } catch let error where Self.canSwitchFormat(error) {
            try Task.checkCancellation()
            return try TimingArchiveParser.parseProtocolPilots(TimingArchiveParser.racePageData(await http.html(at: url)), url: url)
        }
    }
}
