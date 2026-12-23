import KartingCore
import Foundation

struct PrimoArchive {
    static let url = PrimoArchiveParser.url
    let http: any HTTPTransport

    func history(before cursor: Int?) async throws -> ArchivePage {
        let url = PrimoArchiveParser.historyURL(before: cursor)
        return try PrimoArchiveParser.history(await http.html(at: url), before: cursor)
    }

    func startTime(for id: Int) async throws -> Date? {
        let html = try await http.html(at: Self.url.appending(path: String(id)))
        return PrimoArchiveParser.start(in: html)
    }

    func results(for id: Int) async throws -> HeatDetails {
        async let page = http.html(at: Self.url.appending(path: String(id)))
        async let replay = try? http.data(at: PrimoArchiveParser.replayURL(id), accept: "application/json")
        let details = try await PrimoArchiveParser.results(page, id: id, replay: replay)
        try Task.checkCancellation()
        return details
    }

    func kartRankings(for scope: TimingRankingScope) async throws -> [KartRanking] {
        let start = Date.now.addingTimeInterval(-Double(scope.period.days) * 86_400)
        var cursor: Int?
        var sessions: [PrimoArchiveParser.Session] = []
        repeat {
            let url = PrimoArchiveParser.historyURL(before: cursor, from: start)
            let page = try PrimoArchiveParser.sessions(await http.html(at: url), before: cursor, from: start)
            sessions += page
            cursor = page.last.map { Int($0.start.timeIntervalSince1970) }
        } while cursor != nil
        return PrimoArchiveParser.kartRankings(sessions)
    }
}
