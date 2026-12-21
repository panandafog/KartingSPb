import Foundation

extension TimingArchive {
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func parseProtocolPilots(_ data: Data, url: URL) throws -> [Pilot] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let track = TimingProfiles.track(on: url),
              let payload = try? decoder.decode(ProtocolRoster.self, from: data),
              String(payload.id) == url.lastPathComponent else { throw ArchiveError.format }
        return payload.drivers.compactMap { driver in
            guard let id = driver.id, let reference = TimingProfileReference(track: track, kind: .driver, id: id),
                  let name = nonEmpty(driver.name) ?? nonEmpty(driver.displayName) else { return nil }
            let displayName = nonEmpty(driver.displayName)
            return Pilot(reference: reference, name: name, nickname: displayName == name ? nil : displayName)
        }
    }

    static func parseHistory(_ html: String, track: RaceTrack, before cursor: Int?, now: Date = .now) throws -> ArchivePage {
        let dateHeader = #"<div\b[^>]*\bclass=["'][^"']*\bheat-list-date\b[^"']*["'][^>]*>\s*<b>([^<]+)</b>"#
        let heatLink = Self.heatLink(on: track)
        let timeLabel = #"\s*</a>.*?<small\b[^>]*>([^<]+)</small>"#
        let rows = "(?is)\(dateHeader)|\(heatLink)\(timeLabel)"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        let anchor = cursor.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? now
        let components = calendar.dateComponents([.year, .month, .day], from: anchor)
        var year = components.year!
        var previousDay = components.month! * 100 + components.day!
        var days: [RaceDay] = []
        var seenIDs: Set<Int> = []

        for match in ArchiveHTML.matches(rows, in: html) {
            if let date = ArchiveHTML.group(1, of: match, in: html) {
                let parts = date.split(whereSeparator: \.isWhitespace)
                guard parts.count == 2, let monthIndex = months.firstIndex(of: String(parts[0])),
                      let day = Int(parts[1]) else { throw ArchiveError.format }
                let month = monthIndex + 1
                let monthDay = month * 100 + day
                if monthDay > previousDay { year -= 1 }
                previousDay = monthDay
                days.append(RaceDay(id: String(format: "%02d.%02d.%04d", day, month, year)))
                continue
            }
            guard let day = days.indices.last,
                  let idText = ArchiveHTML.group(2, of: match, in: html), let id = Int(idText),
                  let title = ArchiveHTML.group(3, of: match, in: html),
                  let time = ArchiveHTML.group(4, of: match, in: html),
                  seenIDs.insert(id).inserted else { continue }
            let name = unbrandedRaceText(ArchiveHTML.plainText(title)) ?? String(localized: "Заезд")
            let heat = HeatSummary(id: id, name: name, date: days[day].id,
                                   time: ArchiveHTML.plainText(time), driverCount: nil)
            days[day].heats.append(heat)
        }

        guard html.contains("heat-list-date") || html.contains(#"id="heatsDate""#) else {
            throw ArchiveError.format
        }
        let populatedDays = days.filter { !$0.heats.isEmpty }
        guard !populatedDays.isEmpty || days.isEmpty else { throw ArchiveError.format }
        let nextLink = #"(?is)start_time=(\d+)[^"']*["'][^>]*>\s*<b>\s*Next\s*</b>"#
        let next = ArchiveHTML.firstCapture(nextLink, in: html).flatMap { Int($0) }
        return ArchivePage(days: populatedDays, nextCursor: next.flatMap { value in
            if let cursor, value >= cursor { return nil }
            return value
        })
    }

    static func listedDrivers(on track: RaceTrack, in html: String, url: URL) -> [Int: Set<TimingProfileReference>] {
        let rows = ArchiveHTML.matches("(?is)" + heatLink(on: track), in: html)
        let text = html as NSString
        var rosters: [Int: Set<TimingProfileReference>] = [:]
        for (index, match) in rows.enumerated() {
            guard let id = ArchiveHTML.group(1, of: match, in: html).flatMap(Int.init) else { continue }
            let start = NSMaxRange(match.range)
            let end = index + 1 < rows.count ? rows[index + 1].range.location : text.length
            let excerpt = text.substring(with: NSRange(location: start, length: end - start))
            let pilots = TimingProfiles.parseRecentPilots(excerpt, url: url)
            rosters[id, default: []].formUnion(pilots.map(\.reference).filter { $0.track == track })
        }
        return rosters
    }

    private static func heatLink(on track: RaceTrack) -> String {
        #"<a\s+href=["']/tracks/\#(track.rawValue)/heats/(\d+)["'][^>]*>\s*<strong\b[^>]*>(.*?)</strong>"#
    }

    static func parsePage(_ html: String, url: URL) throws -> HeatDetails {
        guard let page = try? JSONDecoder().decode(RacePage.self, from: racePageData(html)),
              String(page.id) == url.lastPathComponent else { throw ArchiveError.format }

        var details = HeatDetails(sourceURL: url, title: unbrandedRaceText(page.name))
        details.startedAt = ArchiveTime.date(page.startedAt, format: "d MMM yyyy, HH:mm")
        if let format = nonEmpty(page.raceLabel) {
            details.metadata.append(ResultFact(label: "Формат", value: raceLabel(format)))
        }
        if page.direction == 1 { details.metadata.append(ResultFact(label: "Направление", value: "Прямое")) }
        if page.direction == 2 { details.metadata.append(ResultFact(label: "Направление", value: "Обратное")) }
        if let temperature = nonEmpty(page.weather?.temperature) {
            details.metadata.append(ResultFact(label: "Температура", value: temperature))
        }
        if let weather = nonEmpty(page.weather?.description) {
            let descriptions = [
                "clear sky": "Ясно", "few clouds": "Малооблачно", "scattered clouds": "Переменная облачность",
                "broken clouds": "Облачно", "overcast clouds": "Пасмурно", "light rain": "Небольшой дождь",
                "light snow": "Небольшой снег", "mist": "Дымка", "fog": "Туман"
            ]
            details.metadata.append(ResultFact(label: "Погода", value: descriptions[weather] ?? weather))
        }
        if let tags = page.tags?.compactMap({ unbrandedRaceText($0.name) }).joined(separator: ", "), !tags.isEmpty {
            details.metadata.append(ResultFact(label: "Серия", value: tags))
        }
        if page.hasStints == true, let karts = page.pitlaneKarts, !karts.isEmpty {
            details.metadata.append(ResultFact(label: "Карты в боксах на старте", value: karts.joined(separator: ", ")))
        }
        details.highlights = (page.achievements ?? []).map { item in
            let labels = [
                "winner": "Победитель", "best-lap": "Лучший круг", "biggest-mover": "Больше всего отыгранных позиций",
                "best-pit" + "stops": "Лучшие остановки в боксах",
                "best-warmup": "Лучший прогрев", "best-stability": "Самый стабильный"
            ]
            var detail = nonEmpty(item.detail)
            if item.kind == "winner", let kart = item.kart { detail = String(localized: "Стартовый карт №\(kart)") }
            if item.kind == "best-lap" { detail = detail?.replacingOccurrences(of: ", lap ", with: String(localized: ", круг ")) }
            if item.kind == "biggest-mover", let value = detail, value.hasSuffix("p") {
                detail = String(localized: "+\(String(value.dropLast())) поз.")
            }
            return ResultFact(label: labels[item.kind] ?? item.label, value: item.subject, comparison: detail)
        }
        if let best = page.bestLap, let driver = page.drivers[safe: best.driver],
           !details.highlights.contains(where: { $0.label == "Лучший круг" }) {
            details.highlights.append(ResultFact(label: "Лучший круг", value: driver.displayName ?? driver.name,
                                                 comparison: String(localized: "\(best.time), круг \(best.lap)")))
        }
        details.pits = (page.pits ?? []).enumerated().map { index, pit in
            PitVisitResult(id: index, lap: pit.lap, time: pit.time == "00:00:00" ? nil : nonEmpty(pit.time),
                          driverID: pit.driverId, driver: nonEmpty(pit.driverName),
                          change: nonEmpty(pit.karts), pitlane: nonEmpty(pit.pitlane))
        }

        let table = ArchiveHTML.firstCapture(#"(?is)<table\b[^>]*\bid=["']lap-table["'][^>]*>(.*?)</table>"#, in: html) ?? ""
        let rowNumbers = ArchiveHTML.matches(#"(?i)\bid=["']lap-(\d+)["']"#, in: table)
            .compactMap { ArchiveHTML.group(1, of: $0, in: table).flatMap(Int.init) }
        details.drivers = page.drivers.enumerated().map { index, driver in
            driverResult(driver, index: index, page: page, rowNumbers: rowNumbers, url: url)
        }
        return details
    }

    static func racePageData(_ html: String) throws -> Data {
        let pattern = #"(?is)<script\b(?=[^>]*\bclass=["']race-data["'])[^>]*>(.*?)</script>"#
        guard let json = ArchiveHTML.firstCapture(pattern, in: html) else { throw ArchiveError.format }
        return Data(json.utf8)
    }

    private static func driverResult(_ driver: PageDriver, index: Int, page: RacePage,
                                     rowNumbers: [Int], url: URL) -> DriverResult {
        let laps: [LapResult] = (page.laps ?? []).enumerated().compactMap { row, cells in
            guard let cell = cells[safe: index] ?? nil, let time = ArchiveTime.milliseconds(cell.time) else { return nil }
            let number = rowNumbers[safe: row] ?? (row + 1)
            var labels: [String] = []
            switch cell.kind {
            case "race": labels.append("Лучший в заезде")
            case "stint": labels.append(page.hasStints == true ? "Лучший в стинте" : "Личный лучший")
            case "pit": labels.append("Заезд в боксы")
            case "joker": labels.append("Джокер")
            default: break
            }
            if page.hasStints == true, cell.stintStart == true, number > 1 { labels.append("Начало стинта") }
            if page.hasStints == true, cell.stintEnd == true { labels.append("Конец стинта") }
            let position = cell.p.flatMap { value in
                nonEmpty(value.hasPrefix("P") ? String(value.dropFirst()) : value)
            }
            return LapResult(id: row, number: number, time: time, position: position, gap: nonEmpty(cell.g),
                             interval: nonEmpty(cell.ig), stint: page.hasStints == true ? cell.stintNumber : nil,
                             labels: labels, isPaceLap: cell.kind != "pit" && cell.kind != "joker")
        }
        let stats = page.stats ?? []
        let best = stats.first(where: { $0.name == "Best" })?.value(at: index)
            ?? laps.filter(\.isPaceLap).compactMap(\.time).min().map(ArchiveTime.formatted)
        let name = nonEmpty(driver.name) ?? nonEmpty(driver.displayName) ?? "Без имени"
        var result = DriverResult(id: driver.id, position: String(index + 1), name: name,
                                  kart: nonEmpty(driver.kart), laps: laps.count, bestLap: best)
        result.lapResults = laps
        result.bestLapNumber = laps.first { $0.isPaceLap && $0.time == ArchiveTime.milliseconds(best) }?.number
        result.leaderGap = stats.first(where: { $0.name == "Gap" })?.value(at: index)
        result.crew = nonEmpty(driver.crew)
        if let displayName = nonEmpty(driver.displayName), displayName != name { result.nickname = displayName }
        result.profile = TimingProfileReference(driver.url, kind: .driver, relativeTo: url)
        result.kartProfile = TimingProfileReference(driver.kartUrl, kind: .kart, relativeTo: url)

        for stat in stats {
            guard let value = stat.value(at: index) else { continue }
            let parts = stat.name.split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[0].hasPrefix("S"), let number = Int(parts[0].dropFirst()) {
                let fact = ResultFact(label: statisticLabel(String(parts[1])), value: value)
                if let existing = result.stints.firstIndex(where: { $0.number == number }) {
                    result.stints[existing].facts.append(fact)
                } else {
                    result.stints.append(StintResult(number: number, facts: [fact]))
                }
            } else {
                result.facts.append(ResultFact(label: statisticLabel(stat.name), value: value,
                                               comparison: nonEmpty((stat.deltas?[safe: index] ?? nil))))
            }
        }
        return result
    }

    private static func statisticLabel(_ name: String) -> String {
        let labels = [
            "gap": "До лидера", "best": "Лучший круг", "avg": "Средний круг", "dev": "Разброс времени",
            "pits": "Время в боксах", "wloss": "Потери на прогреве", "laps": "Круги", "kart": "Карт"
        ]
        return labels[name.lowercased()] ?? name
    }

    private static func raceLabel(_ text: String) -> String {
        text.replacingOccurrences(of: "Time Attack", with: String(localized: "Тайм-аттак"))
            .replacingOccurrences(of: "Qualification", with: String(localized: "Квалификация"))
            .replacingOccurrences(of: "Race", with: String(localized: "Гонка"))
            .replacingOccurrences(of: " laps", with: String(localized: " кр."))
    }

    static func parseResults(_ data: Data, url: URL) throws -> HeatDetails {
        let payload = try decodePayload(data, url: url)
        let track = TimingProfiles.track(on: url)
        let drivers = (payload.drivers ?? []).map { driver in
            let laps = (driver.laps ?? []).compactMap { $0 }.enumerated().compactMap { index, lap -> LapResult? in
                guard let time = lap.time, time > 0 else { return nil }
                return LapResult(id: index, number: lap.number, time: time, position: lap.position.map { String($0) })
            }
            let best = driver.bestLap?.time ?? laps.compactMap(\.time).min()
            return DriverResult(
                id: driver.id,
                position: driver.position.map { String($0) },
                name: driver.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Без имени",
                kart: driver.kartId.map { String($0) },
                laps: laps.count,
                bestLap: best.flatMap { $0 > 0 ? ArchiveTime.formatted($0) : nil },
                bestLapNumber: driver.bestLap?.number,
                leaderGap: nonEmpty(driver.gap),
                profile: track.flatMap { TimingProfileReference(track: $0, kind: .driver, id: driver.id) },
                kartProfile: track.flatMap { track in
                    driver.kartId.flatMap { TimingProfileReference(track: track, kind: .kart, id: $0) }
                },
                lapResults: laps
            )
        }
        var details = HeatDetails(sourceURL: url, title: unbrandedRaceText(payload.name), drivers: drivers)
        details.startedAt = startTime(payload.startedAt)
        return details
    }

    static func parseStartTime(_ data: Data, url: URL) throws -> Date? {
        startTime(try decodePayload(data, url: url).startedAt)
    }

    private static func decodePayload(_ data: Data, url: URL) throws -> HeatPayload {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let payload = try? decoder.decode(HeatPayload.self, from: data),
              String(payload.id) == url.lastPathComponent else { throw ArchiveError.format }
        return payload
    }

    private static func startTime(_ timestamp: String?) -> Date? {
        guard let timestamp else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp)
    }

    private struct HeatPayload: Decodable {
        let id: Int
        let name: String?
        let startedAt: String?
        let drivers: [Driver]?
    }

    private struct Driver: Decodable {
        let id: Int
        let name: String?
        let position: Int?
        let kartId: Int?
        let laps: [Lap?]?
        let bestLap: Lap?
        let gap: String?
    }

    private struct ProtocolRoster: Decodable {
        struct Driver: Decodable {
            let id: Int?
            let name: String?
            let displayName: String?
        }

        let id: Int
        let drivers: [Driver]
    }

    private struct Lap: Decodable {
        let time: Int?
        let number: Int?
        let position: Int?
    }

    private struct RacePage: Decodable {
        let id: Int
        let name: String?
        let startedAt: String?
        let raceLabel: String?
        let direction: Int?
        let weather: Weather?
        let tags: [Tag]?
        let pitlaneKarts: [String]?
        let hasStints: Bool?
        let achievements: [Achievement]?
        let drivers: [PageDriver]
        let laps: [[PageLap?]]?
        let stats: [Statistic]?
        let pits: [Pit]?
        let bestLap: BestLap?
    }

    private struct Weather: Decodable { let temperature: String?; let description: String? }
    private struct Tag: Decodable { let name: String }
    private struct BestLap: Decodable { let lap: Int; let driver: Int; let time: String }

    private struct PageDriver: Decodable {
        let id: Int
        let name: String
        let displayName: String?
        let crew: String?
        let kart: String?
        let kartUrl: String?
        let url: String?
    }

    private struct PageLap: Decodable {
        let time: String?
        let p: String?
        let g: String?
        let ig: String?
        let kind: String?
        let stintNumber: Int?
        let stintStart: Bool?
        let stintEnd: Bool?
    }

    private struct Statistic: Decodable {
        let name: String
        let values: [String?]
        let deltas: [String?]?

        func value(at index: Int) -> String? {
            TimingArchive.nonEmpty(values[safe: index] ?? nil)
        }
    }

    private struct Pit: Decodable {
        let lap: Int
        let time: String?
        let driverId: Int?
        let driverName: String?
        let karts: String?
        let pitlane: String?
    }

    private struct Achievement: Decodable {
        let kind: String
        let label: String
        let subject: String
        let detail: String?
        let kart: String?
    }

    private static func nonEmpty(_ string: String?) -> String? {
        guard let value = string?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
