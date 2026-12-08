import Foundation

enum HeatChartMetric: CaseIterable, Identifiable {
    case position
    case lapTime

    var id: Self { self }
    var title: String {
        switch self {
        case .position: String(localized: "Позиции")
        case .lapTime: String(localized: "Время круга")
        }
    }

    func yValue(_ value: Int) -> Double {
        switch self {
        case .position: -Double(value)
        case .lapTime: Double(value) / 1000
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
        let bestTime: Int?

        func segments(for metric: HeatChartMetric, includeMarkedLaps: Bool) -> [Segment] {
            switch metric {
            case .position: positions
            case .lapTime: includeMarkedLaps ? allTimes : cleanTimes
            }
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

    let drivers: [Driver]
    let hasMarkedLaps: Bool

    init(drivers results: [DriverResult]) {
        drivers = results.enumerated().compactMap { index, result in
            let positions = Self.points(result.lapResults, metric: .position)
            let times = Self.points(result.lapResults, metric: .lapTime)
            let clean = times.filter { $0.result.isPaceLap }
            guard !positions.isEmpty || !times.isEmpty else { return nil }
            return Driver(id: result.id, name: result.name.localizedDriverName, kart: result.kart, colorIndex: index,
                          positions: Self.segments(positions), cleanTimes: Self.segments(clean), allTimes: Self.segments(times),
                          bestTime: clean.map(\.value).min())
        }
        hasMarkedLaps = drivers.contains { driver in
            driver.allTimes.contains { $0.points.contains { !$0.result.isPaceLap } }
        }
    }

    func hasData(for metric: HeatChartMetric) -> Bool {
        drivers.contains { !$0.segments(for: metric, includeMarkedLaps: true).isEmpty }
    }

    static func canChart(_ driver: DriverResult) -> Bool {
        driver.lapResults.contains { lap in
            lap.countsForRace && (lap.number != nil || lap.labels.contains("Старт")) &&
                ((lap.number != nil && (lap.time ?? 0) > 0) || (lap.position.flatMap(Int.init) ?? 0) > 0)
        }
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
            case .lapTime:
                guard let lap = result.number, lap > 0, let time = result.time, time > 0 else { continue }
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
