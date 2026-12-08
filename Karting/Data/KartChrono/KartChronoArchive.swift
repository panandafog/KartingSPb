import Foundation

struct KartChronoArchive {
    let http: any HTTPTransport
    private static let archiveURL = URL(string: "https://rodeodrive.kartchrono.com/archive/")!

    func history() async throws -> [RaceDay] {
        try Self.parseHistory(await http.html(at: Self.archiveURL))
    }

    func results(for heat: HeatSummary) async throws -> HeatDetails {
        var url = Self.archiveURL
        url.append(queryItems: [URLQueryItem(name: "runId", value: String(heat.id))])
        return try Self.parseResults(await http.html(at: url), heat: heat, url: url)
    }

    static func parseHistory(_ html: String) throws -> [RaceDay] {
        let dateHeader = #"<div\b[^>]*\bclass=["']archiveDateHeader["'][^>]*>([^<]+)</div>"#
        let heatLink = #"<a\b[^>]*\bhref=["']\?runId=(\d+)(?:&[^"']*)?["'][^>]*>(.*?)</a>"#
        let rows = "(?is)\(dateHeader)|\(heatLink)"
        var days: [RaceDay] = []
        var seenIDs: Set<Int> = []

        for match in ArchiveHTML.matches(rows, in: html) {
            if let date = ArchiveHTML.group(1, of: match, in: html) {
                days.append(RaceDay(id: ArchiveHTML.plainText(date)))
                continue
            }
            guard let day = days.indices.last,
                  let idText = ArchiveHTML.group(2, of: match, in: html), let id = Int(idText),
                  let row = ArchiveHTML.group(3, of: match, in: html),
                  let title = ArchiveHTML.firstCapture(#"(?is)\bid=["']archiveRunName["'][^>]*>\s*<div\b[^>]*>(.*?)</div>"#, in: row),
                  let time = field("archiveRunStart", in: row),
                  seenIDs.insert(id).inserted else { continue }
            let count = field("archiveRunRacersCount", in: row)
                .flatMap { $0.split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) } }
            let name = unbrandedRaceText(ArchiveHTML.plainText(title)) ?? String(localized: "Заезд")
            let configuration = ArchiveHTML.firstCapture(#"(?is)\bclass=["']trackConfigName["'][^>]*>(.*?)</div>"#, in: row)
                .map(ArchiveHTML.plainText)
            days[day].heats.append(HeatSummary(id: id, name: name, date: days[day].id,
                                               time: time, driverCount: count, configuration: configuration, source: .kartChronoArchive))
        }

        guard !days.isEmpty || html.contains("id='archiveContainer'") || html.contains("id=\"archiveContainer\"") else {
            throw ArchiveError.format
        }
        let populatedDays = days.filter { !$0.heats.isEmpty }
        guard !populatedDays.isEmpty || !html.contains("archiveDataRow") else { throw ArchiveError.format }
        return populatedDays
    }

    static func parseResults(_ html: String, heat: HeatSummary, url: URL) throws -> HeatDetails {
        let embedded = ArchiveHTML.firstCapture(#"(?s)\bvar\s+jsCompetitors\s*=\s*(\{.*?\})\s*;"#, in: html)
        let competitors = embedded.flatMap {
            try? JSONDecoder().decode([String: Competitor].self, from: Data($0.utf8))
        }
        let starts = ArchiveHTML.matches(#"(?is)<div\b[^>]*\bid=["']dataRow["'][^>]*\bcompetitorId\s*=\s*["']?(-?\d+)[^>]*>"#, in: html)
        let page = html as NSString
        let results = starts.enumerated().compactMap { index, match -> DriverResult? in
            guard let idText = ArchiveHTML.group(1, of: match, in: html), let id = Int(idText) else { return nil }
            let start = NSMaxRange(match.range)
            let end = index + 1 < starts.count ? starts[index + 1].range.location : page.length
            let row = page.substring(with: NSRange(location: start, length: end - start))
            let competitor = competitors?[idText]
            let lapCount = field("laps", in: row).flatMap(Int.init) ?? competitor?.laps
            let laps = decodeLaps(competitor?.binaryLaps).map { lap in
                guard let lapCount, lapCount > 0, let number = lap.number, number > lapCount,
                      lap.countsForRace, lap.labels.contains("Финиш") else {
                    return lap
                }
                var extraLap = lap
                extraLap.countsForRace = false
                extraLap.isPaceLap = false
                extraLap.labels.append("После финиша")
                return extraLap
            }
            let best = field("best_lap_time", in: row)
            let embeddedName = competitor?.name?.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespaces)
            var result = DriverResult(
                id: id,
                position: field("pos", in: row),
                name: field("name", in: row) ?? embeddedName ?? "Без имени",
                kart: field("num", in: row) ?? competitor?.num,
                laps: lapCount,
                bestLap: best
            )
            result.lapResults = laps
            result.bestLapNumber = laps.first { $0.isPaceLap && $0.time == ArchiveTime.milliseconds(best) }?.number
            result.leaderGap = field("diff", in: row)
            result.facts = statistics(for: laps)
            let fields = [
                ("Модель карта", field("kart_type", in: row)),
                ("До лидера", result.leaderGap),
                ("До предыдущего", field("gap", in: row)),
                ("Время сессии", field("session_time", in: row)),
                ("Средний круг сессии", field("avg_session_lap", in: row)),
                ("Общее время", competitor?.totalTime.flatMap { $0 > 0 ? ArchiveTime.formatted($0) : nil }),
                ("Теоретический круг", competitor?.theoreticalLap.flatMap { $0 > 0 ? ArchiveTime.formatted($0) : nil }),
                ("Остановки в боксах", field("pits_count", in: row)),
                ("Время в боксах", field("pit_time", in: row))
            ]
            result.facts += fields.compactMap { label, value in value.map { ResultFact(label: label, value: $0) } }
            return result
        }
        guard !results.isEmpty || competitors?.isEmpty == true else { throw ArchiveError.format }
        var details = HeatDetails(sourceURL: url, drivers: results)
        let day = field("runStartDate", in: html) ?? heat.date
        details.startedAt = ArchiveTime.date("\(day) \(heat.time)", format: "dd.MM.yyyy HH:mm")
        if let name = unbrandedRaceText(field("race_name", in: html)) {
            details.metadata.append(ResultFact(label: "Серия", value: name))
        }
        if let configuration = unbrandedRaceText(heat.configuration) {
            details.metadata.append(ResultFact(label: "Конфигурация", value: configuration))
        }
        let ranking = #"(?is)\bid=["']resultsTable["'][^>]*\bclass=["'][^"']*\b(sortByPos|sortByLap)\b"#
        if let order = ArchiveHTML.firstCapture(ranking, in: html) {
            details.metadata.append(ResultFact(label: "Зачёт", value: order == "sortByPos" ? "По позиции" : "По лучшему кругу"))
        }
        if let parameter = field("run_param", in: html), ArchiveTime.milliseconds(parameter) != nil {
            details.metadata.append(ResultFact(label: "Время заезда", value: parameter))
        }
        if let first = results.first(where: { $0.position == "1" }) {
            details.highlights.append(ResultFact(label: "Первое место", value: first.name))
        }
        return details
    }

    static func decodeLaps(_ encoded: String?) -> [LapResult] {
        guard let encoded, let data = Data(base64Encoded: encoded) else { return [] }
        return decodeLaps(data)
    }

    static func decodeLaps(_ data: Data) -> [LapResult] {
        // The archive uses the 52-byte little-endian records read by its web lap viewer.
        let width = 52
        guard data.count.isMultiple(of: width) else { return [] }
        return data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: width).map { offset in
                func integer(_ index: Int) -> Int {
                    Int(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + index, as: Int32.self)))
                }
                func positive(_ index: Int) -> Int? {
                    let value = integer(index)
                    return value > 0 ? value : nil
                }
                let number = positive(8)
                let time = positive(32)
                let flags = integer(44)
                let timestamp = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 36, as: UInt64.self))
                let markers = [
                    (1, "Прогрев"), (4, "Жёлтый флаг"), (8, "Красный флаг"), (16, "Финиш"),
                    (32, "Личный лучший"), (4096, "Лучший в заезде"), (1 << 20, "Удалён"),
                    (1 << 21, "Не засчитан"), (1 << 22, "Въезд в боксы"), (1 << 23, "Выезд из боксов")
                ]
                var labels = markers.compactMap { bit, text in flags & bit != 0 ? text : nil }
                if number == nil && time == nil && flags & 2 != 0 { labels.append("Старт") }
                let countsForRace = flags & (1 | (1 << 20) | (1 << 21)) == 0
                let isPaceLap = countsForRace && number != nil && time != nil && flags & ((1 << 22) | (1 << 23)) == 0
                return LapResult(id: integer(4), number: number, time: time, position: positive(16).map(String.init),
                                 raceLap: positive(12), sectors: [20, 24, 28, 48].map(positive),
                                 recordedAt: timestamp > 0 ? Date(timeIntervalSince1970: Double(timestamp) / 1000) : nil,
                                 labels: labels, isPaceLap: isPaceLap, countsForRace: countsForRace)
            }
        }
        .sorted { ($0.recordedAt ?? .distantPast, $0.id) < ($1.recordedAt ?? .distantPast, $1.id) }
    }

    private static func statistics(for laps: [LapResult]) -> [ResultFact] {
        let timed = laps.filter(\.isPaceLap)
        let times = timed.compactMap(\.time).map(Double.init)
        guard !times.isEmpty else { return [] }
        let mean = times.reduce(0, +) / Double(times.count)
        var facts = [ResultFact(label: "Средний круг", value: ArchiveTime.formatted(Int(mean.rounded())))]
        if times.count > 1 {
            let deviation = (times.reduce(0) { $0 + pow($1 - mean, 2) } / Double(times.count)).squareRoot()
            facts.append(ResultFact(label: "Разброс времени", value: ArchiveTime.formatted(Int(deviation.rounded()))))
        }
        for sector in 0..<4 {
            if let best = timed.compactMap({ $0.sectors[sector] }).min() {
                facts.append(ResultFact(label: String(localized: "Лучший сектор \(sector + 1)"), value: ArchiveTime.formatted(best)))
            }
        }
        return facts
    }

    private struct Competitor: Decodable {
        let num: String?
        let name: String?
        let laps: Int?
        let totalTime: Int?
        let theoreticalLap: Int?
        let binaryLaps: String?

        enum CodingKeys: String, CodingKey {
            case num, name, laps
            case totalTime = "total_time"
            case theoreticalLap = "theor_lap"
            case binaryLaps = "binary_laps"
        }
    }

    private static func field(_ id: String, in html: String) -> String? {
        let pattern = #"(?is)<div\b[^>]*\bid=["']"# + id + #"["'][^>]*>(.*?)</div>"#
        guard let raw = ArchiveHTML.firstCapture(pattern, in: html) else { return nil }
        let value = ArchiveHTML.plainText(raw)
        return value.isEmpty ? nil : value
    }
}
