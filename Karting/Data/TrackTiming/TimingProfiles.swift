import Foundation

extension TimingProfileReference {
    init?(_ path: String?, kind: Kind, relativeTo page: URL) {
        guard let track = TimingProfiles.track(on: page),
              let id = TimingProfiles.linkedID(path, section: kind.rawValue, relativeTo: page) else { return nil }
        self.init(track: track, kind: kind, id: id)
    }

    var url: URL {
        TimingArchive.baseURL.appending(path: track.rawValue).appending(path: kind.rawValue).appending(path: String(id))
    }
}

struct TimingProfiles: PilotCatalog {
    let http: any HTTPTransport

    func recentPilots(for track: RaceTrack) async throws -> [Pilot] {
        if track == .primo { return [] }
        let url = TimingArchive.archiveURL(for: track)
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
        return Self.parseRecentPilots(html, url: url)
    }

    static func parseRecentPilots(_ html: String, url: URL) -> [Pilot] {
        let pattern = #"(?is)<a\b[^>]*\bhref=["']([^"']*/drivers/\d+(?:\?[^"']*)?)["'][^>]*>(.*?)</a>"#
        var seen: Set<TimingProfileReference> = []
        return ArchiveHTML.matches(pattern, in: html).compactMap { match in
            let path = ArchiveHTML.group(1, of: match, in: html)
            guard let reference = TimingProfileReference(path, kind: .driver, relativeTo: url),
                  let label = ArchiveHTML.group(2, of: match, in: html).map(ArchiveHTML.plainText), !label.isEmpty,
                  seen.insert(reference).inserted else { return nil }
            return Pilot(reference: reference, name: label)
        }
    }

    func pilotRankings(for scope: TimingRankingScope) async throws -> [PilotRanking] {
        if scope.track == .primo { return [] }
        let url = Self.rankingURL(for: scope, kind: .driver)
        return try Self.parsePilotRankings(await http.html(at: url), url: url)
    }

    static func parsePilotRankings(_ html: String, url: URL) throws -> [PilotRanking] {
        var rankings: [PilotRanking] = []
        var seen: Set<TimingProfileReference> = []
        let rows = try rankingRows(in: html)
        for cells in rows {
            guard cells.count == 6,
                  let reference = TimingProfileReference(href(in: cells[1]), kind: .driver, relativeTo: url),
                  let bestLap = ArchiveTime.milliseconds(ArchiveHTML.plainText(cells[3])),
                  seen.insert(reference).inserted else { continue }
            let name = ArchiveHTML.plainText(cells[1])
            rankings.append(PilotRanking(pilot: Pilot(reference: reference, name: name.isEmpty ? nil : name), bestLap: bestLap))
        }
        if rankings.isEmpty && !rows.isEmpty { throw ArchiveError.format }
        return rankings
    }

    func kartRankings(for scope: TimingRankingScope) async throws -> [KartRanking] {
        if scope.track == .primo { return try await PrimoArchive(http: http).kartRankings(for: scope) }
        let url = Self.rankingURL(for: scope, kind: .kart)
        let index = try Self.parseKartRankings(await http.html(at: url), url: url)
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

    static func parseKartRankings(_ html: String, url: URL) throws -> [KartRanking] {
        let rows = try rankingRows(in: html)
        var seen: Set<TimingProfileReference> = []
        let rankings = rows.compactMap { cells -> KartRanking? in
            guard cells.count == 5,
                  let reference = TimingProfileReference(href(in: cells[0]), kind: .kart, relativeTo: url),
                  let bestLap = ArchiveTime.milliseconds(ArchiveHTML.plainText(cells[1])),
                  seen.insert(reference).inserted else { return nil }
            return KartRanking(id: reference, bestLap: bestLap)
        }
        if rankings.isEmpty && !rows.isEmpty { throw ArchiveError.format }
        return rankings
    }

    static func rankingURL(for scope: TimingRankingScope, kind: TimingProfileReference.Kind) -> URL {
        let url = TimingArchive.baseURL.appending(path: scope.track.rawValue).appending(path: kind.rawValue)
        return timesURL(url, period: scope.period)
    }

    private func kartSample(_ kart: TimingProfileReference, period: TimingPeriod) async -> KartLapSample? {
        guard let profile = try? await profile(kart, period: period) else { return nil }
        return KartLapSample(results: profile.results)
    }

    private static func rankingRows(in html: String) throws -> [[String]] {
        if let body = ArchiveHTML.firstCapture(#"(?is)<tbody\b[^>]*>(.*?)</tbody>"#, in: html) {
            return captures(#"(?is)<tr\b[^>]*>(.*?)</tr>"#, in: body).map { captures(#"(?is)<td\b[^>]*>(.*?)</td>"#, in: $0) }
        }
        if html.range(of: #">\s*No (?:data|results)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return []
        }
        throw ArchiveError.format
    }

    func profile(_ reference: TimingProfileReference, period: TimingPeriod) async throws -> TimingProfile {
        if reference.track == .primo {
            let rankings = try await kartRankings(for: TimingRankingScope(track: .primo, period: period))
            let sample = rankings.first { $0.id == reference }?.sample
            return TimingProfile(name: String(localized: "Карт №\(reference.id)"), lapCount: nil,
                                 heatCount: sample?.heatCount, results: sample?.results ?? [])
        }
        guard let url = profileURL(reference, period: period) else { throw ArchiveError.format }
        return try Self.parse(await http.html(at: url), reference: reference)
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
            let url = TimingArchive.historyURL(for: track, before: cursor)
            let html = try await http.html(at: url)
            let page = try TimingArchive.parseHistory(html, track: track, before: cursor)
            let rosters = TimingArchive.listedDrivers(on: track, in: html, url: url)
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
        return Self.url(for: reference, period: period)
    }

    static func url(for reference: TimingProfileReference, period: TimingPeriod) -> URL {
        reference.kind == .kart ? timesURL(reference.url, period: period) : reference.url
    }

    private static func timesURL(_ baseURL: URL, period: TimingPeriod) -> URL {
        var url = baseURL
        url.append(queryItems: [URLQueryItem(name: "m", value: "times"), URLQueryItem(name: "p", value: period.rawValue)])
        return url
    }

    static func parse(_ html: String, reference: TimingProfileReference, now: Date = .now) throws -> TimingProfile {
        let isDriver = reference.kind == .driver
        let heading = isDriver ? "h2" : "h4"
        let pattern = #"(?is)<\#(heading)\b[^>]*>(.*?)</\#(heading)>"#
        guard let title = ArchiveHTML.firstCapture(pattern, in: html).map(ArchiveHTML.plainText), !title.isEmpty,
              isDriver || title == "Kart \(reference.id)" else { throw ArchiveError.format }

        let counterpartKind: TimingProfileReference.Kind = isDriver ? .kart : .driver
        let lapCount = isDriver ? count("Laps", in: html) : nil
        let heatCount = isDriver ? count("Heats", in: html) : nil
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ArchiveTime.moscow
        let year = calendar.component(.year, from: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now

        let body = ArchiveHTML.firstCapture(#"(?is)<tbody\b[^>]*>(.*?)</tbody>"#, in: html) ?? ""
        let rows = captures(#"(?is)<tr\b[^>]*>(.*?)</tr>"#, in: body)
        let results = rows.enumerated().compactMap { index, row -> TimingProfileResult? in
            let cells = captures(#"(?is)<td\b[^>]*>(.*?)</td>"#, in: row)
            guard cells.count == 4 else { return nil }
            let heatCell = cells[isDriver ? 0 : 2]
            guard let heatID = linkedID(href(in: heatCell), section: "heats", relativeTo: reference.url),
                  let time = ArchiveTime.milliseconds(ArchiveHTML.plainText(cells[isDriver ? 2 : 0])) else { return nil }
            let counterpartCell = cells[1]
            let counterpart = TimingProfileReference(href(in: counterpartCell), kind: counterpartKind, relativeTo: reference.url)
            let when = ArchiveHTML.plainText(cells[3])
            var date = ArchiveTime.date("\(year) \(when)", format: "yyyy MMM d, HH:mm")
            if let candidate = date, candidate >= tomorrow {
                date = ArchiveTime.date("\(year - 1) \(when)", format: "yyyy MMM d, HH:mm")
            }
            let counterpartName = ArchiveHTML.plainText(counterpartCell)
            let heat = HeatSummary(id: heatID, name: unbrandedRaceText(ArchiveHTML.plainText(heatCell)) ?? String(localized: "Заезд"),
                                   date: date?.formatted(ArchiveTime.archiveDate) ?? when,
                                   time: date?.formatted(ArchiveTime.archiveClock) ?? "",
                                   driverCount: nil)
            return TimingProfileResult(id: index, heat: heat, lapTime: time, date: date, when: when,
                                       counterpart: counterpart, counterpartName: counterpartName.isEmpty ? nil : counterpartName)
        }
        if results.isEmpty && !rows.isEmpty && (!isDriver || (heatCount ?? 0) > 0) { throw ArchiveError.format }
        return TimingProfile(name: isDriver ? title : "Карт №\(reference.id)", lapCount: lapCount,
                             heatCount: heatCount, results: results, activityDays: isDriver ? activityDays(in: html) : [])
    }

    private struct ActivityCalendar: Decodable { let values: [String: Int] }

    private static func activityDays(in html: String) -> [Date] {
        let pattern = #"(?is)<script\b[^>]*\bid=["']calendar-heatmap-data["'][^>]*>(.*?)</script>"#
        guard let json = ArchiveHTML.firstCapture(pattern, in: html),
              let calendar = try? JSONDecoder().decode(ActivityCalendar.self, from: Data(json.utf8)) else { return [] }
        return calendar.values.compactMap { day, laps in
            laps > 0 ? ArchiveTime.date(day, format: "yyyy-MM-dd") : nil
        }.sorted(by: >)
    }

    static func track(on url: URL) -> RaceTrack? {
        let components = url.pathComponents
        guard url.scheme == "https", url.host == TimingArchive.baseURL.host,
              components.count >= 3, components[1] == "tracks",
              let track = RaceTrack(rawValue: components[2]) else { return nil }
        return track
    }

    static func linkedID(_ path: String?, section: String, relativeTo page: URL) -> Int? {
        guard let path, let url = URL(string: path, relativeTo: page)?.absoluteURL,
              let track = track(on: page), self.track(on: url) == track else { return nil }
        let components = url.pathComponents
        guard components.count == 5, components[3] == section, let id = Int(components[4]), id > 0 else { return nil }
        return id
    }

    private static func captures(_ pattern: String, in text: String) -> [String] {
        ArchiveHTML.matches(pattern, in: text).compactMap { ArchiveHTML.group(1, of: $0, in: text) }
    }

    private static func href(in cell: String) -> String? {
        ArchiveHTML.firstCapture(#"(?is)<a\b[^>]*\bhref=["']([^"']+)["']"#, in: cell)
    }

    private static func count(_ label: String, in html: String) -> Int? {
        let pattern = #"(?is)<b\b[^>]*>\s*\#(label):\s*</b>\s*(\d+)"#
        return ArchiveHTML.firstCapture(pattern, in: html).flatMap(Int.init)
    }
}
