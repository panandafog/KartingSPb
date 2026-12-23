import KartingCore
import Foundation

struct TimingProfiles: PilotCatalog {
    let http: any HTTPTransport

    func recentPilots(for track: RaceTrack) async throws -> [Pilot] {
        if track == .primo { return [] }
        let url = TimingArchiveParser.archiveURL(for: track)
        var racesURL = url
        racesURL.append(queryItems: [URLQueryItem(name: "m", value: "races")])
        async let all = recentPilots(at: url)
        async let races = recentPilots(at: racesURL)
        let lists = await [all, races]
        try Task.checkCancellation()
        guard lists.contains(where: { $0 != nil }) else { throw ArchiveError.server }
        var seen: Set<TimingProfileReference> = []
        return lists.compactMap { $0 }.flatMap { $0 }.filter { seen.insert($0.id).inserted }
    }

    private func recentPilots(at url: URL) async -> [Pilot]? {
        guard let html = try? await http.html(at: url) else { return nil }
        return TimingProfileParser.parseRecentPilots(html, url: url)
    }

    func pilotRankings(for scope: TimingRankingScope) async throws -> [PilotRanking] {
        if scope.track == .primo { return [] }
        let url = TimingProfileParser.rankingURL(for: scope, kind: .driver)
        return try TimingProfileParser.parsePilotRankings(await http.html(at: url), url: url)
    }

    func kartRankings(for scope: TimingRankingScope) async throws -> [KartRanking] {
        if scope.track == .primo { return try await PrimoArchive(http: http).kartRankings(for: scope) }
        let url = TimingProfileParser.rankingURL(for: scope, kind: .kart)
        let index = try TimingProfileParser.parseKartRankings(await http.html(at: url), url: url)
        let ranked = await withTaskGroup(of: (Int, KartLapSample?).self) { group in
            var results = index
            for position in index.indices.prefix(4) {
                let kart = index[position].id
                group.addTask { await (position, kartSample(kart, period: scope.period)) }
            }
            var pending = index.indices.dropFirst(4).makeIterator()
            for await (position, sample) in group {
                results[position].sample = sample
                if !Task.isCancelled, let next = pending.next() {
                    let kart = index[next].id
                    group.addTask { await (next, kartSample(kart, period: scope.period)) }
                }
            }
            return results
        }
        try Task.checkCancellation()
        return ranked
    }

    private func kartSample(_ kart: TimingProfileReference, period: TimingPeriod) async -> KartLapSample? {
        guard let profile = try? await profile(kart, period: period) else { return nil }
        return KartLapSample(results: profile.results)
    }

    func profile(_ reference: TimingProfileReference, period: TimingPeriod) async throws -> TimingProfile {
        if reference.track == .primo {
            let rankings = try await kartRankings(for: TimingRankingScope(track: .primo, period: period))
            let sample = rankings.first { $0.id == reference }?.sample
            return TimingProfile(name: String(localized: "Карт №\(reference.id)"), lapCount: nil,
                                 heatCount: sample?.heatCount, results: sample?.results ?? [])
        }
        guard let url = profileURL(reference, period: period) else { throw ArchiveError.format }
        return try TimingProfileParser.parse(await http.html(at: url), reference: reference)
    }

    func listedHeats(for drivers: Set<TimingProfileReference>, on day: Date) async throws -> [TimingProfileReference: [HeatSummary]] {
        guard let track = drivers.first?.track, drivers.allSatisfy({ $0.kind == .driver && $0.track == track }),
              let range = ArchiveTime.day(containing: day) else { return [:] }
        let date = range.lowerBound.formatted(ArchiveTime.archiveDate)
        var cursor = Int(range.upperBound.timeIntervalSince1970)
        var heats: [TimingProfileReference: [HeatSummary]] = [:]
        var seen = Set<Int>()
        while cursor > Int(range.lowerBound.timeIntervalSince1970) {
            try Task.checkCancellation()
            let url = TimingArchiveParser.historyURL(for: track, before: cursor)
            let html = try await http.html(at: url)
            let page = try TimingArchiveParser.parseHistory(html, track: track, before: cursor)
            let rosters = TimingArchiveParser.listedDrivers(on: track, in: html, url: url)
            for heat in page.days.filter({ $0.id == date }).flatMap(\.heats) where seen.insert(heat.id).inserted {
                for driver in drivers.intersection(rosters[heat.id] ?? []) { heats[driver, default: []].append(heat) }
            }
            guard let next = page.nextCursor, next < cursor else { break }
            cursor = next
        }
        return heats
    }

    func profileURL(_ reference: TimingProfileReference, period: TimingPeriod) -> URL? {
        if reference.track == .primo { return PrimoArchive.url }
        return TimingProfileParser.url(for: reference, period: period)
    }
}
