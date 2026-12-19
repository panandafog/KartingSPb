import Charts
import SwiftUI

var lapTrendFill: LinearGradient {
    LinearGradient(colors: [.accentColor.opacity(0.28), .accentColor.opacity(0.015)], startPoint: .top, endPoint: .bottom)
}

struct LapTrendChart: View {
    let trend: LapTrend
    var showsAverage = false
    @State private var selectedDate: Date?

    var body: some View {
        let averages = showsAverage ? trend.runningAverages : []
        let domain = timeDomain
        let best = trend.points.min { $0.milliseconds < $1.milliseconds }
        let highlight = selectedPoint ?? best
        VStack(alignment: .leading, spacing: 8) {
            if let highlight {
                HStack(alignment: .firstTextBaseline) {
                    Text(ArchiveTime.formatted(highlight.milliseconds))
                        .font(.system(.title2, design: .rounded, weight: .bold)).monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    Text(highlight.date.formatted(ArchiveTime.displayDate)).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(highlight.title).font(.caption).foregroundStyle(.secondary)
            }
            Chart {
                ForEach(trend.points) { point in
                    AreaMark(x: date(point), yStart: .value(String(localized: "Секунды"), domain.lowerBound), yEnd: seconds(point))
                        .foregroundStyle(lapTrendFill)
                        .accessibilityHidden(true)
                    LineMark(x: date(point), y: seconds(point), series: .value(String(localized: "Ряд"), String(localized: "Лучший круг")))
                        .foregroundStyle(by: .value(String(localized: "Время"), String(localized: "Лучший круг")))
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                    PointMark(x: date(point), y: seconds(point))
                        .symbolSize(point.id == highlight?.id ? 72 : 18)
                        .foregroundStyle(by: .value(String(localized: "Время"), String(localized: "Лучший круг")))
                        .accessibilityLabel(point.title)
                        .accessibilityValue(ArchiveTime.formatted(point.milliseconds))
                }
                ForEach(averages) { point in
                    LineMark(x: date(point), y: seconds(point), series: .value(String(localized: "Ряд"), String(localized: "Среднее")))
                        .foregroundStyle(by: .value(String(localized: "Время"), String(localized: "Среднее")))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 3]))
                    PointMark(x: date(point), y: seconds(point))
                        .foregroundStyle(by: .value(String(localized: "Время"), String(localized: "Среднее")))
                        .symbol(.diamond)
                        .accessibilityLabel(String(localized: "Среднее к заезду «\(point.title)»"))
                        .accessibilityValue(ArchiveTime.formatted(point.milliseconds))
                }
                if let selectedPoint {
                    RuleMark(x: date(selectedPoint)).foregroundStyle(.secondary.opacity(0.35))
                        .accessibilityHidden(true)
                }
            }
            .chartForegroundStyleScale([String(localized: "Лучший круг"): Color.accentColor, String(localized: "Среднее"): Color.secondary])
            .chartLegend(averages.isEmpty ? .hidden : .visible)
            .chartXScale(domain: dateDomain)
            .chartYScale(domain: domain)
            .chartYAxisLabel(String(localized: "с"))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { value in
                    AxisTick()
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(date.formatted(showsClock ? ArchiveTime.displayClock : Self.shortDate))
                        }
                    }
                }
            }
            .chartXSelection(value: $selectedDate)
            .frame(height: 180)
        }
    }

    private var selectedPoint: LapTrendPoint? {
        guard let selectedDate else { return nil }
        return trend.points.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
    }

    private var dateDomain: ClosedRange<Date> {
        let first = trend.points.first?.date ?? .now
        let last = trend.points.last?.date ?? first
        let padding = max(60, last.timeIntervalSince(first) * 0.05)
        return first.addingTimeInterval(-padding)...last.addingTimeInterval(padding)
    }

    private var timeDomain: ClosedRange<Double> {
        let times = trend.points.map { Double($0.milliseconds) / 1000 }
        let minTime = times.min() ?? 0
        let maxTime = times.max() ?? 1
        let padding = max(0.1, (maxTime - minTime) * 0.1)
        return max(0, minTime - padding)...(maxTime + padding)
    }

    private var showsClock: Bool {
        dateDomain.upperBound.timeIntervalSince(dateDomain.lowerBound) < 86_400
    }

    private func date(_ point: LapTrendPoint) -> PlottableValue<Date> { .value(String(localized: "Дата"), point.date) }
    private func seconds(_ point: LapTrendPoint) -> PlottableValue<Double> { .value(String(localized: "Секунды"), Double(point.milliseconds) / 1000) }

    private static let shortDate = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: ArchiveTime.moscow)
}
