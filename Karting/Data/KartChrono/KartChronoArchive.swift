import KartingCore
import Foundation

struct KartChronoArchive {
    let http: any HTTPTransport
    private static let archiveURL = URL(string: "https://rodeodrive.kartchrono.com/archive/")!

    func history() async throws -> [RaceDay] {
        try KartChronoParser.parseHistory(await http.html(at: Self.archiveURL))
    }

    func results(for heat: HeatSummary) async throws -> HeatDetails {
        var url = Self.archiveURL
        url.append(queryItems: [URLQueryItem(name: "runId", value: String(heat.id))])
        return try KartChronoParser.parseResults(await http.html(at: url), heat: heat, url: url)
    }
}
