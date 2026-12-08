import Foundation

struct TimingArchive {
    let http: any HTTPTransport
    static let baseURL = URL(string: "https://timing.batyrshin.name/tracks/")!

    func history(track: RaceTrack, before cursor: Int?) async throws -> ArchivePage {
        let url = Self.historyURL(for: track, before: cursor)
        return try Self.parseHistory(await http.html(at: url), track: track, before: cursor)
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
        if let page = try? await http.html(at: url), let details = try? Self.parsePage(page, url: url) {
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
