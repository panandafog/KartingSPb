import KartingCore
import Foundation

struct PrimoArchive {
    static let url = URL(string: "https://kart-center.com/en/results/primo-karting")!
    let http: any HTTPTransport

    struct Session: Sendable {
        let heat: HeatSummary
        let start: Date
        let drivers: [DriverResult]
    }

    func history(before cursor: Int?) async throws -> ArchivePage {
        let sessions = try await sessions(before: cursor)
        let grouped = Dictionary(grouping: sessions, by: \.heat.date)
        var seen = Set<String>()
        let days = sessions.compactMap { session -> RaceDay? in
            let date = session.heat.date
            guard seen.insert(date).inserted else { return nil }
            return RaceDay(id: date, heats: grouped[date, default: []].map(\.heat))
        }
        return ArchivePage(days: days, nextCursor: sessions.last.map { Int($0.start.timeIntervalSince1970) }, before: cursor)
    }

    func sessions(before cursor: Int? = nil, from start: Date? = nil) async throws -> [Session] {
        var url = Self.url
        if let start { url.append(queryItems: [.init(name: "from", value: Self.queryDate(start))]) }
        let upper = cursor.map { Date(timeIntervalSince1970: Double($0)) }
        if let upper { url.append(queryItems: [.init(name: "to", value: Self.queryDate(upper))]) }
        let sessions = try Self.parseSessions(await http.html(at: url))
        return sessions.filter { session in
            (upper.map { session.start < $0 } ?? true) && (start.map { session.start >= $0 } ?? true)
        }
    }

    func startTime(for id: Int) async throws -> Date? {
        let html = try await http.html(at: Self.url.appending(path: String(id)))
        return Self.start(in: html)
    }

    func results(for id: Int) async throws -> HeatDetails {
        let url = Self.url.appending(path: String(id))
        async let page = http.html(at: url)
        async let replay = loadReplay(id)
        var details = try Self.parseDetails(await page, url: url)
        let laps = await replay?.lapsByDriver ?? [:]
        for index in details.drivers.indices {
            let driver = details.drivers[index]
            let recorded = laps[.init(name: driver.name, kart: driver.kart)] ?? []
            details.drivers[index].lapResults = recorded
            details.drivers[index].bestLapNumber = recorded.first { $0.time == ArchiveTime.milliseconds(driver.bestLap) }?.number
        }
        details.lapDataUnavailable = details.drivers.allSatisfy { $0.lapResults.isEmpty }
        return details
    }

    func kartRankings(for scope: TimingRankingScope) async throws -> [KartRanking] {
        let start = Date.now.addingTimeInterval(-Double(scope.period.days) * 86_400)
        var cursor: Int?
        var samples: [TimingProfileReference: [TimingProfileResult]] = [:]
        repeat {
            let sessions = try await sessions(before: cursor, from: start)
            for session in sessions {
                for driver in session.drivers {
                    guard let kart = driver.kartProfile, let lap = ArchiveTime.milliseconds(driver.bestLap) else { continue }
                    samples[kart, default: []].append(TimingProfileResult(
                        id: session.heat.id, heat: session.heat, lapTime: lap, date: session.start, when: "",
                        counterpart: nil, counterpartName: driver.name
                    ))
                }
            }
            cursor = sessions.last.map { Int($0.start.timeIntervalSince1970) }
        } while cursor != nil
        return samples.compactMap { kart, results in
            guard let best = results.map(\.lapTime).min() else { return nil }
            return KartRanking(id: kart, bestLap: best, sample: KartLapSample(results: results))
        }
    }

    private func loadReplay(_ id: Int) async -> Replay? {
        let url = URL(string: "https://kart-center.com/api/replay/")!.appending(path: String(id))
        guard let data = try? await http.data(at: url, accept: "application/json") else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(Replay.self, from: data)
    }

    static func parseSessions(_ html: String) throws -> [Session] {
        let pattern = #"(?is)<h3>\s*<a\b[^>]*href="/en/results/primo-karting/(\d+)"[^>]*>(.*?)</a>(.*?)</p>\s*<div\b[^>]*>\s*(<table\b.*?</table>)"#
        let sessions = ArchiveHTML.matches(pattern, in: html).compactMap { match -> Session? in
            guard let id = ArchiveHTML.group(1, of: match, in: html).flatMap(Int.init),
                  let title = ArchiveHTML.group(2, of: match, in: html),
                  let header = ArchiveHTML.group(3, of: match, in: html), let date = start(in: header),
                  let table = ArchiveHTML.group(4, of: match, in: html) else { return nil }
            let rows = drivers(in: table)
            let heat = HeatSummary(id: id, name: ArchiveHTML.plainText(title), date: date.formatted(ArchiveTime.archiveDate),
                                   time: date.formatted(ArchiveTime.archiveClock), driverCount: rows.count,
                                   configuration: configuration(in: header), source: .kartCenterArchive)
            return Session(heat: heat, start: date, drivers: rows)
        }
        if sessions.isEmpty && !html.contains("No archived results") && !html.contains("No sessions match") {
            throw ArchiveError.format
        }
        return sessions.sorted { $0.start > $1.start }
    }

    static func parseDetails(_ html: String, url: URL) throws -> HeatDetails {
        guard let header = ArchiveHTML.firstCapture(#"(?is)(<h1\b.*?<p class="session-sub">.*?</p>)"#, in: html),
              let startedAt = start(in: header),
              let table = ArchiveHTML.firstCapture(#"(?is)Final classification</h2>\s*<div\b[^>]*>\s*(<table\b.*?</table>)"#, in: html) else {
            throw ArchiveError.format
        }
        let title = ArchiveHTML.firstCapture(#"(?is)<h1\b[^>]*>([^<]+)"#, in: header).map(ArchiveHTML.plainText)
        let metadata = configuration(in: header).map { [ResultFact(label: "Конфигурация", value: $0)] } ?? []
        return HeatDetails(sourceURL: url, title: title, startedAt: startedAt, metadata: metadata, drivers: drivers(in: table))
    }

    private static func start(in html: String) -> Date? {
        ArchiveHTML.firstCapture(#"(?i)<time\b[^>]*datetime="([^"]+)""#, in: html).flatMap {
            try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0)
        }
    }

    private static func configuration(in html: String) -> String? {
        ArchiveHTML.firstCapture(#"(?is)<p class="session-sub">(.*?)\s*—\s*<time"#, in: html).map(ArchiveHTML.plainText)
    }

    private static func queryDate(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().dateSeparator(.dash))
    }

    private static func drivers(in table: String) -> [DriverResult] {
        let columns = PrimoHTML.cells("th", in: table)
        return ArchiveHTML.matches(#"(?is)<tr\b[^>]*>(.*?)</tr>"#, in: table).enumerated().compactMap { index, match in
            guard let row = ArchiveHTML.group(1, of: match, in: table) else { return nil }
            let cells = PrimoHTML.cells("td", in: row)
            guard cells.count == columns.count else { return nil }
            func value(_ column: String) -> String? {
                guard let index = columns.firstIndex(of: column) else { return nil }
                return PrimoHTML.value(cells[index])
            }
            guard let name = value("Driver") else { return nil }
            let kart = value("Kart")
            let facts = ["S1", "S2", "S3", "Last lap", "Interval"].compactMap { column -> ResultFact? in
                guard let text = value(column) else { return nil }
                let label = ["Last lap": "Последний круг", "Interval": "Интервал"][column] ?? column
                return ResultFact(label: label, value: text)
            }
            return DriverResult(id: index, position: value("Pos."), name: name, kart: kart, laps: value("Laps").flatMap(Int.init),
                                bestLap: value("Best lap"), leaderGap: value("Gap"), kartProfile: kart.flatMap(Int.init).flatMap {
                                    TimingProfileReference(track: .primo, kind: .kart, id: $0)
                                }, facts: facts)
        }
    }
}

extension PrimoArchive {
    struct Replay: Decodable {
        struct Frame: Decodable {
            let rows: [Row]
        }

        struct Row: Decodable {
            let position: Int?
            let kartNo: String?
            let driver: String?
            let s1: String?
            let s2: String?
            let s3: String?
            let lastLap: String?
            let laps: Int?
            let gap: String?
            let interval: String?
        }

        let frames: [Frame]

        var lapsByDriver: [DriverKey: [LapResult]] {
            var laps: [DriverKey: [Int: LapResult]] = [:]
            for frame in frames {
                for row in frame.rows {
                    guard let number = row.laps, number > 0, let name = row.driver,
                          let time = ArchiveTime.milliseconds(row.lastLap) else { continue }
                    let key = DriverKey(name: name, kart: row.kartNo)
                    guard laps[key]?[number] == nil else { continue }
                    laps[key, default: [:]][number] = LapResult(
                        id: number, number: number, time: time, position: row.position.map(String.init), gap: row.gap,
                        interval: row.interval, sectors: [row.s1, row.s2, row.s3].map(ArchiveTime.milliseconds)
                    )
                }
            }
            return laps.mapValues { $0.values.sorted { $0.id < $1.id } }
        }
    }

    struct DriverKey: Hashable {
        let name: String
        let kart: String?
    }
}

enum PrimoHTML {
    static func cells(_ tag: String, in html: String) -> [String] {
        ArchiveHTML.matches("(?is)<\(tag)\\b[^>]*>(.*?)</\(tag)>", in: html).compactMap {
            ArchiveHTML.group(1, of: $0, in: html).map(ArchiveHTML.plainText)
        }
    }

    static func value(_ text: String) -> String? {
        ["", "-", "–", "—"].contains(text) ? nil : text
    }
}
