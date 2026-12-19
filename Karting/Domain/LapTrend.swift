import Foundation

struct LapTrendPoint: Identifiable {
    let id: String
    let title: String
    let date: Date
    let milliseconds: Int
}

struct LapTrend {
    let points: [LapTrendPoint]

    init(points: [LapTrendPoint]) {
        self.points = points.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    var runningAverages: [LapTrendPoint] {
        var total = 0.0
        return points.enumerated().compactMap { index, point in
            total += Double(point.milliseconds)
            guard index > 0 else { return nil }
            let mean = (total / Double(index + 1)).rounded()
            guard let milliseconds = Int(exactly: mean) else { return nil }
            return LapTrendPoint(id: point.id, title: point.title, date: point.date, milliseconds: milliseconds)
        }
    }
}

enum ProgressPeriod: CaseIterable {
    case day, week, month, year, all

    var title: String {
        switch self {
        case .day: String(localized: "День")
        case .week: String(localized: "Неделя")
        case .month: String(localized: "Месяц")
        case .year: String(localized: "Год")
        case .all: String(localized: "Все")
        }
    }

    func intervals(for dates: [Date]) -> [DateInterval] {
        let component: Calendar.Component
        switch self {
        case .day: component = .day
        case .week: component = .weekOfYear
        case .month: component = .month
        case .year: component = .year
        case .all: return []
        }
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = ArchiveTime.moscow
        return Set(dates.compactMap { calendar.dateInterval(of: component, for: $0) }).sorted { $0.start < $1.start }
    }
}

struct ProgressFilter {
    var period: ProgressPeriod = .all
    var start: Date?

    func interval(in intervals: [DateInterval]) -> DateInterval? {
        intervals.first { $0.start == start } ?? intervals.last
    }

    func includes(_ date: Date?, in interval: DateInterval?) -> Bool {
        guard period != .all else { return true }
        guard let date, let interval else { return false }
        return date >= interval.start && date < interval.end
    }
}
