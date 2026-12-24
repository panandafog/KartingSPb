import KartingCore
import Foundation

enum HeatChartMetric: Hashable, Identifiable {
    case position
    case lapTime
    case sector(Int)

    var id: Self { self }
    var title: String {
        switch self {
        case .position: String(localized: "Позиции")
        case .lapTime: String(localized: "Время круга")
        case .sector(let number): String(localized: "Сектор \(number)")
        }
    }

    func yValue(_ value: Int) -> Double {
        switch self {
        case .position: -Double(value)
        case .lapTime, .sector: Double(value) / 1000
        }
    }
}

struct HeatChartData {
    struct Driver: Identifiable {
        let id: Int
        let name: String
        let kart: String?
        let colorIndex: Int
        let positions: [Segment]
        let cleanTimes: [Segment]
        let allTimes: [Segment]
        let sectors: [Int: [Segment]]

        func segments(for metric: HeatChartMetric, includeMarkedLaps: Bool) -> [Segment] {
            switch metric {
            case .position: positions
            case .lapTime: includeMarkedLaps ? allTimes : cleanTimes
            case .sector(let number):
                includeMarkedLaps ? sectors[number] ?? [] : HeatChartData.segments(
                    (sectors[number] ?? []).flatMap(\.points).filter { $0.result.isPaceLap })
            }
        }

        func best(for metric: HeatChartMetric, includeMarkedLaps: Bool) -> Int? {
            guard metric != .position else { return nil }
            return segments(for: metric, includeMarkedLaps: includeMarkedLaps).flatMap(\.points).map(\.value).min()
        }
    }

    struct Segment: Identifiable {
        let id: Int
        var points: [Point]
    }

    struct Point: Identifiable {
        let lap: Int
        let value: Int
        let result: LapResult

        var id: Int { lap }
    }

    struct PublishedSector: Identifiable {
        struct Reading: Identifiable {
            let id: Int
            let name: String
            let kart: String?
            let time: Int
        }

        let id: Int
        let readings: [Reading]
    }

    let drivers: [Driver]
    let metrics: [HeatChartMetric]

    init(drivers results: [DriverResult]) {
        let chartDrivers = results.enumerated().compactMap { index, result -> Driver? in
            let positions = Self.points(result.lapResults, metric: .position)
            let times = Self.points(result.lapResults, metric: .lapTime)
            let clean = times.filter { $0.result.isPaceLap }
            let sectors = Dictionary(uniqueKeysWithValues: Self.sectorNumbers(result.lapResults).map { number in
                (number, Self.segments(Self.points(result.lapResults, metric: .sector(number))))
            })
            guard !positions.isEmpty || !times.isEmpty || !sectors.isEmpty else { return nil }
            return Driver(id: result.id, name: result.name.localizedDriverName, kart: result.kart, colorIndex: index,
                          positions: Self.segments(positions), cleanTimes: Self.segments(clean), allTimes: Self.segments(times), sectors: sectors)
        }
        drivers = chartDrivers
        let sectorMetrics = Set(chartDrivers.flatMap { $0.sectors.keys }).sorted().map(HeatChartMetric.sector)
        metrics = [.position, .lapTime].filter { metric in
            chartDrivers.contains { !$0.segments(for: metric, includeMarkedLaps: true).isEmpty }
        } + sectorMetrics
    }

    func hasData(for metric: HeatChartMetric) -> Bool {
        metrics.contains(metric)
    }

    func hasMarkedLaps(for metric: HeatChartMetric) -> Bool {
        drivers.contains { driver in
            driver.segments(for: metric, includeMarkedLaps: true).contains { $0.points.contains { !$0.result.isPaceLap } }
        }
    }

    static func canChart(_ driver: DriverResult) -> Bool {
        driver.lapResults.contains { lap in
            guard lap.countsForRace else { return false }
            let numbered = (lap.number ?? 0) > 0
            let position = (lap.position.flatMap(Int.init) ?? 0) > 0
            return (numbered && (position || (lap.time ?? 0) > 0 || lap.sectors.contains { ($0 ?? 0) > 0 })) ||
                (position && lap.labels.contains("Старт"))
        }
    }

    var hasComparableSectors: Bool {
        metrics.contains { metric in
            guard case .sector(let number) = metric else { return false }
            return drivers.filter { !($0.sectors[number] ?? []).isEmpty }.count > 1
        }
    }

    static func publishedSectorComparison(_ drivers: [DriverResult]) -> [PublishedSector] {
        (1...3).compactMap { number in
            let readings = drivers.compactMap { driver -> PublishedSector.Reading? in
                let fact = driver.facts.first { $0.label == "S\(number)" }
                guard let time = ArchiveTime.milliseconds(fact?.value) else { return nil }
                return .init(id: driver.id, name: driver.name.localizedDriverName, kart: driver.kart, time: time)
            }.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
            return readings.count > 1 ? .init(id: number, readings: readings) : nil
        }
    }

    private static func sectorNumbers(_ laps: [LapResult]) -> [Int] {
        let sectors = laps.lazy.filter { $0.countsForRace && ($0.number ?? 0) > 0 }
            .flatMap { lap in lap.sectors.indices.filter { (lap.sectors[$0] ?? 0) > 0 }.map { $0 + 1 } }
        return Set(sectors).sorted()
    }

    private static func points(_ laps: [LapResult], metric: HeatChartMetric) -> [Point] {
        var points: [Int: Point] = [:]
        for result in laps where result.countsForRace {
            switch metric {
            case .position:
                guard let position = result.position.flatMap(Int.init), position > 0 else { continue }
                if let lap = result.number, lap > 0 {
                    points[lap] = Point(lap: lap, value: position, result: result)
                } else if result.labels.contains("Старт") {
                    points[0] = Point(lap: 0, value: position, result: result)
                }
            case .lapTime, .sector:
                let time: Int?
                if case .sector(let number) = metric {
                    let index = number - 1
                    time = result.sectors.indices.contains(index) ? result.sectors[index] : nil
                } else {
                    time = result.time
                }
                guard let lap = result.number, lap > 0, let time, time > 0 else { continue }
                if points[lap]?.result.isPaceLap == true && !result.isPaceLap { continue }
                points[lap] = Point(lap: lap, value: time, result: result)
            }
        }
        return points.values.sorted { $0.lap < $1.lap }
    }

    private static func segments(_ points: [Point]) -> [Segment] {
        var segments: [Segment] = []
        for point in points {
            if let last = segments.indices.last, segments[last].points.last?.lap == point.lap - 1 {
                segments[last].points.append(point)
            } else {
                segments.append(Segment(id: point.lap, points: [point]))
            }
        }
        return segments
    }
}
