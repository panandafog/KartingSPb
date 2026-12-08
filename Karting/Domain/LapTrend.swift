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
