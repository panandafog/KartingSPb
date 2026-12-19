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

    static let baseURL = URL(string: "https://timing.batyrshin.name/tracks/")!

    func history(track: RaceTrack, before cursor: Int?) async throws -> ArchivePage {
        let url = Self.historyURL(for: track, before: cursor)
        if let page = pages.value(for: url) { return page }
        let page = try Self.parseHistory(await http.html(at: url), track: track, before: cursor)
        if let cursor, !page.days.isEmpty {
            pages.insert(page, for: url, dated: Date(timeIntervalSince1970: Double(cursor)))
        }
        return page
    }

    func pilotSearchPage(track: RaceTrack, before cursor: Int?) async throws -> (ArchivePage, [Pilot]) {
        let url = Self.historyURL(for: track, before: cursor)
        let html = try await http.html(at: url)
        return (try Self.parseHistory(html, track: track, before: cursor), TimingProfiles.parseRecentPilots(html, url: url))
    }

    static func historyURL(for track: RaceTrack, before cursor: Int?) -> URL {
        var url = archiveURL(for: track)
        if let cursor { url.append(queryItems: [URLQueryItem(name: "start_time", value: String(cursor))]) }
        return url
    }

    func results(track: RaceTrack, heatID: Int) async throws -> HeatDetails {
        let url = Self.archiveURL(for: track).appending(path: String(heatID))
        if let details = protocols.value(for: url) { return details }
        if let page = try? await http.html(at: url), let details = try? Self.parsePage(page, url: url) {
            if !details.drivers.isEmpty, !details.lapDataUnavailable {
                protocols.insert(details, for: url, dated: details.startedAt)
            }
            return details
        }
        try Task.checkCancellation()
        let data = try await http.data(at: url, accept: "application/json")
        return try Self.parseResults(data, url: url)
    }

    static func archiveURL(for track: RaceTrack) -> URL {
        baseURL.appending(path: track.rawValue).appending(path: "heats")
    }

    func startTime(track: RaceTrack, heatID: Int) async throws -> Date? {
        let url = Self.archiveURL(for: track).appending(path: String(heatID))
        let data = try await http.data(at: url, accept: "application/json")
        return try Self.parseStartTime(data, url: url)
    }

    func protocolPilots(track: RaceTrack, heatID: Int) async throws -> [Pilot] {
        let url = Self.archiveURL(for: track).appending(path: String(heatID))
        do {
            let data = try await http.data(at: url, accept: "application/json")
            return try Self.parseProtocolPilots(data, url: url)
        } catch let error where error is ArchiveError || error is HTTPResponseError {
            try Task.checkCancellation()
            return try Self.parseProtocolPilots(Self.racePageData(await http.html(at: url)), url: url)
        }
    }
}
