import KartingCore
import Foundation

struct PrimoRecords {
    let http: any HTTPTransport

    func results() async throws -> PrimoPublicResults {
        let widget = PrimoRecordsParser.widget
        async let apex = try? http.html(at: widget)
        async let archive = try? http.html(at: PrimoArchive.url)
        var groups = await apex.map(PrimoRecordsParser.parseWidget) ?? []
        let page = await archive
        if let page, let records = PrimoRecordsParser.parseHallOfFame(page) { groups.append(records) }
        let sessions = page.flatMap { try? PrimoArchiveParser.parseSessions($0) } ?? []
        try Task.checkCancellation()
        guard !groups.isEmpty || !sessions.isEmpty else { throw ArchiveError.server }
        let rosters = sessions.compactMap { session -> PrimoPublicResults.Roster? in
            let names = session.drivers.compactMap(\.publishedName)
            return names.isEmpty ? nil : .init(heat: session.heat, names: names)
        }
        return PrimoPublicResults(records: groups, recentRosters: rosters)
    }
}
