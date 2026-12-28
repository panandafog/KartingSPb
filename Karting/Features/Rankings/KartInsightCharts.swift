import Charts
import KartingCore
import SwiftUI

struct KartDailyChart: View {
    typealias Point = KartPaceAdjustment.Benchmark.DailyBest
    let row: KartPaceAdjustment.Benchmark
    @Environment(\.locale) private var locale
    @State private var selection: Date?

    var body: some View {
        let points = row.dailyBests
        let groups = segments
        let bounds = domain
        if let first = points.first, let last = points.last, first.day < last.day {
            let focus = nearest(to: selection) ?? last
            VStack(alignment: .leading, spacing: 10) {
                Text("Лучшие круги по дням").font(.headline)
                HStack(alignment: .firstTextBaseline) {
                    Text(dayLabel(focus.day)).foregroundStyle(.secondary)
                    Spacer()
                    Text(ArchiveTime.formatted(focus.timeMS)).font(.headline.monospacedDigit())
                }
                .font(.subheadline)
                Chart {
                    ForEach(groups.indices, id: \.self) { index in
                        ForEach(groups[index], id: \.day) { point in
                            let x = date(point)
                            let y = seconds(point)
                            AreaMark(x: x, yStart: .value("", bounds.lowerBound), yEnd: y, series: .value("", index))
                                .foregroundStyle(lapTrendFill)
                                .accessibilityHidden(true)
                            LineMark(x: x, y: y, series: .value("", index))
                                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                                .foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                    if let median = row.medianDailyBestMS {
                        RuleMark(y: .value(String(localized: "Медиана"), median / 1000))
                            .foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .accessibilityHidden(true)
                    }
                    ForEach(points, id: \.day) { point in
                        PointMark(x: date(point), y: seconds(point))
                            .symbolSize(point.day == focus.day ? 76 : 24)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel(dayLabel(point.day))
                            .accessibilityValue(ArchiveTime.formatted(point.timeMS))
                    }
                }
                .chartXScale(domain: first.day...last.day, range: .plotDimension(padding: 6))
                .chartYScale(domain: bounds)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                        AxisGridLine()
                        AxisValueLabel()
                    }
                }
                .chartXSelection(value: Binding(get: { selection }, set: { if let day = $0 { selection = day } }))
                .frame(height: 136)
                HStack {
                    Text(dayLabel(first.day))
                    Spacer()
                    Text(dayLabel(last.day))
                }
                .font(.caption).foregroundStyle(.secondary)
                if let median = row.medianDailyBestMS {
                    HStack {
                        Path { path in
                            path.move(to: .zero)
                            path.addLine(to: CGPoint(x: 18, y: 0))
                        }.stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .frame(width: 18, height: 1)
                        LabeledContent("Медиана по дням", value: ArchiveTime.formatted(Int(median.rounded())))
                            .monospacedDigit()
                    }.font(.subheadline)
                }
                Text("Время в секундах. Чем ниже точка, тем быстрее круг. Коснитесь графика, чтобы выбрать день.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func nearest(to selection: Date?) -> Point? {
        guard let selection else { return nil }
        return row.dailyBests.min { abs($0.day.timeIntervalSince(selection)) < abs($1.day.timeIntervalSince(selection)) }
    }

    private var segments: [[Point]] {
        var groups: [[Point]] = []
        for point in row.dailyBests {
            if let last = groups.last?.last, point.day.timeIntervalSince(last.day) <= 86_400 {
                groups[groups.count - 1].append(point)
            } else {
                groups.append([point])
            }
        }
        return groups
    }

    private var domain: ClosedRange<Double> {
        let fast = Double(row.fastestMS) / 1000
        let slow = Double(row.dailyBests.map(\.timeMS).max() ?? row.fastestMS) / 1000
        let padding = max(0.06, (slow - fast) * 0.15)
        return max(0, fast - padding)...(slow + padding)
    }

    private func dayLabel(_ day: Date) -> String {
        day.formatted(Date.FormatStyle(locale: locale, timeZone: ArchiveTime.moscow).day().month(.abbreviated))
    }

    private func date(_ point: Point) -> PlottableValue<Date> { .value(String(localized: "Дата"), point.day) }
    private func seconds(_ point: Point) -> PlottableValue<Double> { .value(String(localized: "Секунды"), Double(point.timeMS) / 1000) }
}

struct KartDeltaBar: View {
    let label: String
    let gap: Double
    let limit: Double
    var emphasized = false
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .subheadline) private var columnWidth: CGFloat = 44

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(label).fixedSize().frame(minWidth: columnWidth, alignment: .leading)
                bar.frame(minWidth: 42)
                ZStack(alignment: .trailing) {
                    kartGap(-limit, locale: locale).bold().hidden()
                    kartGap(limit, locale: locale).bold().hidden()
                    kartGap(gap, locale: locale)
                }.fixedSize().monospacedDigit()
            }
            VStack(spacing: 5) {
                LabeledContent { kartGap(gap, locale: locale) } label: { Text(label) }
                bar
            }
        }
        .font(.subheadline)
        .fontWeight(emphasized ? .bold : .regular)
        .padding(.vertical, emphasized ? 5 : 0)
        .background {
            if emphasized { RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)).padding(.horizontal, -6) }
        }
        .accessibilityElement(children: .combine)
    }

    private var bar: some View {
        GeometryReader { proxy in
            let half = proxy.size.width / 2
            let span = half * CGFloat(abs(gap) / max(limit, 1))
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary).frame(height: 8)
                if gap != 0 {
                    Capsule().fill(gap < 0 ? Color.teal : Color.accentColor)
                        .frame(width: span, height: 8)
                        .offset(x: gap < 0 ? half - span : half)
                }
                Rectangle().fill(.secondary).frame(width: 1, height: 16).offset(x: half - 0.5)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }
}

struct KartVoteBar: View {
    let number: String
    let match: KartPaceAdjustment.HeadToHead

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("На каком карте пилоты были быстрее").font(.subheadline)
            HStack {
                Text(verbatim: "№\(number) · \(match.wins)").accessibilityLabel("Быстрее на №\(number)").accessibilityValue("\(match.wins)")
                Spacer()
                if match.ties > 0 {
                    Text(verbatim: "= \(match.ties)").foregroundStyle(.secondary)
                        .accessibilityLabel("Одинаковое время").accessibilityValue("\(match.ties)")
                }
                Spacer()
                Text(verbatim: "\(match.losses) · №\(match.opponent)")
                    .accessibilityLabel("Быстрее на №\(match.opponent)").accessibilityValue("\(match.losses)")
            }
            .font(.caption.bold()).monospacedDigit()
            GeometryReader { proxy in
                let unit = proxy.size.width / CGFloat(max(1, match.drivers))
                HStack(spacing: 0) {
                    Color.accentColor.frame(width: unit * CGFloat(match.wins))
                    Color.secondary.opacity(0.3).frame(width: unit * CGFloat(match.ties))
                    Color.teal.frame(width: unit * CGFloat(match.losses))
                }
            }
            .frame(height: 10).clipShape(Capsule()).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct KartGroupPlot: View {
    let current: Double
    let values: [Double]
    @Environment(\.locale) private var locale

    var body: some View {
        if values.count >= 3, let first = values.min(), let last = values.max(), first < last {
            VStack(spacing: 6) {
                Canvas { context, size in
                    let width = max(0, size.width - 18)
                    let y = size.height / 2
                    func x(_ value: Double) -> CGFloat { 9 + width * CGFloat((value - first) / (last - first)) }
                    context.fill(Path(CGRect(x: 9, y: y - 1, width: width, height: 2)), with: .color(.secondary.opacity(0.3)))
                    context.fill(Path(CGRect(x: x(0) - 0.5, y: 0, width: 1, height: size.height)), with: .color(.secondary))
                    for value in values where value != current {
                        let dot = CGRect(x: x(value) - 3, y: y - 3, width: 6, height: 6)
                        context.fill(Path(ellipseIn: dot), with: .color(.secondary.opacity(0.7)))
                    }
                    let ring = CGRect(x: x(current) - 9, y: y - 9, width: 18, height: 18)
                    context.fill(Path(ellipseIn: ring), with: .color(.accentColor.opacity(0.25)))
                    context.fill(Path(ellipseIn: ring.insetBy(dx: 3, dy: 3)), with: .color(.accentColor))
                }
                .frame(height: 26).accessibilityHidden(true)
                HStack {
                    Text("Быстрее · \(percent(first))")
                    Spacer()
                    Text("\(percent(last)) · Медленнее")
                }.font(.caption.monospacedDigit())
                Text("Выделена оценка этого карта. Вертикальная черта показывает середину группы.")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func percent(_ value: Double) -> String {
        let style = FloatingPointFormatStyle<Double>.Percent(locale: locale)
            .precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))
        return (value / 100).formatted(style)
    }
}
