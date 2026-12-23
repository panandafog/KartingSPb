import KartingCore
import Foundation

struct KartChronoArchive {
    let http: any HTTPTransport

    func history() async throws -> [RaceDay] {
        try KartChronoParser.parseHistory(await http.html(at: TimingRoutes.kartChronoArchive))
    }

    func results(for heat: HeatSummary) async throws -> HeatDetails {
        let url = TimingRoutes.kartChronoResults(heat.id)
        return try KartChronoParser.parseResults(await http.html(at: url), heat: heat, url: url)
    }
}
