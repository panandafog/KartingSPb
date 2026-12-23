import KartingCore
import Foundation

struct ActivityBoxObservedRace: Identifiable, Codable, Sendable {
    struct Driver: Codable, Sendable {
        let name: String?
        let position: Int?
        let kart: String?
        let lapCount: Int?
        let bestLap: Int?
        let averageLap: Int?
        let gap: String?
        let interval: String?
        let laps: [Lap]
        var personID: String?
    }

    struct Lap: Codable, Sendable {
        let number: Int
        let time: Int
        let position: Int?
        let kart: String?
        let gap: String?
        let interval: String?
        let receivedAt: Date
    }

    let id: UUID
    let title: String
    let startedAt: Date?
    let firstObservedAt: Date
    let startReceivedAt: Date?
    let finishReceivedAt: Date
    let drivers: [Driver]
    let kartChanges: [KartChangeResult]?
    let venueTrack: RaceTrack?

    var track: RaceTrack { venueTrack ?? .premium }

    var bestLapByKart: [String: Int] {
        var best: [String: Int] = [:]
        for lap in drivers.flatMap(\.laps) {
            guard lap.time > 0, let kart = ActivityBoxKartRecord.kartNumber(lap.kart) else { continue }
            best[kart] = min(best[kart] ?? lap.time, lap.time)
        }
        return best
    }

    func matches(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || title.localizedStandardContains(query)
            || drivers.contains { $0.name?.localizedStandardContains(query) == true }
    }

    var details: HeatDetails {
        let results = drivers.enumerated().map { index, driver in
            var result = DriverResult(id: index, position: driver.position.map(String.init), name: driver.name ?? "Без имени",
                                      kart: driver.kart, laps: driver.lapCount, bestLap: driver.bestLap.map(ArchiveTime.formatted))
            result.activityBoxPersonID = driver.personID
            result.bestLapNumber = driver.laps.first { $0.time == driver.bestLap }?.number
            let bestLapKarts = Set(driver.laps.filter { $0.time == driver.bestLap }.compactMap { ActivityBoxKartRecord.kartNumber($0.kart) })
            result.bestLapKart = bestLapKarts.count == 1 ? bestLapKarts.first : nil
            result.leaderGap = driver.gap
            result.facts = driverFacts(driver)
            result.lapResults = driver.laps.map { lap in
                var labels = [String(localized: "Пакет получен \(lap.receivedAt.formatted(Self.receivedClock))")]
                if let kart = lap.kart { labels.append(String(localized: "Карт №\(kart)")) }
                return LapResult(id: lap.number, number: lap.number, time: lap.time, position: lap.position.map(String.init),
                                 gap: lap.gap, interval: lap.interval, labels: labels)
            }
            return result
        }
        let winner = drivers.first { $0.position == 1 }?.name
        let highlights = winner.map { [ResultFact(label: "Победитель", value: $0)] } ?? []
        return HeatDetails(title: title, startedAt: startedAt, metadata: timingFacts, highlights: highlights,
                           drivers: results, kartChanges: kartChanges ?? [])
    }

    private var timingFacts: [ResultFact] {
        let label = startReceivedAt == nil ? "Наблюдение с (МСК)" : "Старт получен (МСК)"
        let from = (startReceivedAt ?? firstObservedAt).formatted(Self.receivedClock)
        let recorded = drivers.reduce(0) { $0 + $1.laps.count }
        return [
            ResultFact(label: label, value: from),
            ResultFact(label: "Финиш получен (МСК)", value: finishReceivedAt.formatted(Self.receivedClock)),
            ResultFact(label: "Записано кругов", value: String(recorded))
        ]
    }

    private func driverFacts(_ driver: Driver) -> [ResultFact] {
        var facts = [ResultFact(label: "Записано кругов", value: String(driver.laps.count))]
        if let average = driver.averageLap {
            facts.append(ResultFact(label: "Средний круг по табло", value: ArchiveTime.formatted(average)))
        }
        if let gap = driver.gap { facts.append(ResultFact(label: "Отставание по табло", value: gap)) }
        if let interval = driver.interval { facts.append(ResultFact(label: "До предыдущего по табло", value: interval)) }
        return facts
    }

    private static let receivedClock = Date.FormatStyle(date: .omitted, time: .standard, timeZone: ArchiveTime.moscow)
}

struct ActivityBoxKartRace: Identifiable, Sendable {
    let race: ActivityBoxObservedRace
    let bestLap: Int

    var id: UUID { race.id }
    var date: Date { race.startedAt ?? race.firstObservedAt }
    var trendPoint: LapTrendPoint {
        LapTrendPoint(id: id.uuidString, title: race.title, date: date, milliseconds: bestLap)
    }
}

protocol ActivityBoxObservedRaces: Sendable {
    func recordedRaces(on track: RaceTrack) async -> [ActivityBoxObservedRace]
    func archivedKartStatistics(on track: RaceTrack) async -> [ActivityBoxObservedKart]
    func kartHistory(for kart: String, on track: RaceTrack) async -> [ActivityBoxKartRace]
}
