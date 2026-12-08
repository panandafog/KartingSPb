import Charts
import SwiftUI

struct HeatChartsView: View {
    let title: String
    let source: DataSource
    private let data: HeatChartData
    @State private var metric: HeatChartMetric
    @State private var includeMarkedLaps: Bool
    @State private var selectedLap: Int?
    @State private var chartSelection: Double?
    @State private var hiddenDrivers: Set<Int> = []
    @State private var showingDrivers = false

    init(title: String, drivers: [DriverResult], source: DataSource, initialMetric: HeatChartMetric = .position) {
        self.title = title
        self.source = source
        let data = HeatChartData(drivers: drivers)
        self.data = data
        _metric = State(initialValue: data.hasData(for: initialMetric) ? initialMetric :
                        (initialMetric == .position ? .lapTime : .position))
        _includeMarkedLaps = State(initialValue: !data.drivers.contains { !$0.cleanTimes.isEmpty })
    }

    var body: some View {
        let visible = data.drivers.filter { !hiddenDrivers.contains($0.id) }
        let points = visible.flatMap { segments($0).flatMap(\.points) }
        List {
            Section {
                DataSourceNotice(source)
                Picker("График", selection: $metric) {
                    ForEach(HeatChartMetric.allCases) { metric in
                        Text(metric.title).tag(metric)
                    }
                }
                .pickerStyle(.segmented)
                if metric == .lapTime && data.hasMarkedLaps {
                    Toggle("Круги с отметками", isOn: $includeMarkedLaps)
                }
                if let bounds = lapBounds(points) {
                    let lap = currentLap(in: bounds)
                    plot(visible, points: points, bounds: bounds, lap: lap)
                        .frame(height: 285)
                        .padding(.vertical, 8)
                    Stepper(lapName(lap), value: Binding(get: { currentLap(in: bounds) }, set: { selectedLap = $0 }),
                            in: bounds)
                    lapReadings(visible, lap: lap)
                } else {
                    Text(emptyMessage)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(title)
            } footer: {
                if !points.isEmpty {
                    Text(metric == .position ? String(localized: "Позиция после пересечения отсечки каждого круга.") :
                         String(localized: "По горизонтали указан номер круга каждого пилота."))
                }
            }
        }
        .navigationTitle("Графики")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if data.drivers.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingDrivers = true } label: {
                        Label("Пилоты на графике", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $showingDrivers) { driverPicker }
    }

    private var emptyMessage: String {
        if !data.hasData(for: metric) {
            return metric == .position
                ? String(localized: "В протоколе нет позиций по кругам")
                : String(localized: "В протоколе нет времени по кругам")
        }
        if hiddenDrivers.isEmpty { return String(localized: "Для этого графика доступны только круги с отметками") }
        return String(localized: "Выберите пилотов, у которых есть данные для этого графика")
    }

    private func segments(_ driver: HeatChartData.Driver) -> [HeatChartData.Segment] {
        driver.segments(for: metric, includeMarkedLaps: includeMarkedLaps)
    }

    private func plot(_ drivers: [HeatChartData.Driver], points: [HeatChartData.Point],
                      bounds: ClosedRange<Int>, lap: Int) -> some View {
        let range = yRange(points)
        return Chart {
            RuleMark(x: .value(String(localized: "Выбранный круг"), Double(lap)))
                .foregroundStyle(Color.secondary.opacity(0.55))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .accessibilityHidden(true)
            ForEach(drivers) { driver in
                ForEach(segments(driver)) { segment in
                    let series = "\(driver.id)/\(segment.id)"
                    let isolated = segment.points.count == 1
                    ForEach(segment.points) { point in
                        marks(point, driver: driver, series: series, isolated: isolated, selected: point.lap == lap)
                    }
                }
            }
        }
        .chartXScale(domain: (Double(bounds.lowerBound) - 0.35)...(Double(bounds.upperBound) + 0.35))
        .chartYScale(domain: range)
        .chartXAxis {
            AxisMarks(values: lapTicks(bounds)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text(number == 0 ? String(localized: "Старт") : "\(Int(number))") }
                }
            }
        }
        .chartYAxis {
            if metric == .position {
                AxisMarks(position: .leading, values: positionTicks(range)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let number = value.as(Double.self) { Text("P\(Int(-number))") }
                    }
                }
            } else {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 6)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(number.formatted(.number.precision(.fractionLength(0...2))))
                        }
                    }
                }
            }
        }
        .chartXAxisLabel(String(localized: "Круг"))
        .chartYAxisLabel(metric == .position ? String(localized: "Место") : String(localized: "с"))
        .chartXSelection(value: $chartSelection)
        .onChange(of: chartSelection) { _, value in
            if let value { selectedLap = min(max(Int(value.rounded()), bounds.lowerBound), bounds.upperBound) }
        }
        .accessibilityLabel(metric.title)
    }

    @ChartContentBuilder
    private func marks(_ point: HeatChartData.Point, driver: HeatChartData.Driver, series: String, isolated: Bool,
                       selected: Bool) -> some ChartContent {
        let x = PlottableValue.value(String(localized: "Круг"), Double(point.lap))
        let y = PlottableValue.value(metric.title, metric.yValue(point.value))
        let color = driverColor(driver.colorIndex)
        let dash: [CGFloat] = driver.colorIndex >= Self.palette.count ? [5, 3] : []
        let isBestTime = metric == .lapTime && point.result.isPaceLap && driver.bestTime == point.value
        LineMark(x: x, y: y, series: .value(String(localized: "Линия"), series))
            .interpolationMethod(.linear)
            .lineStyle(StrokeStyle(lineWidth: 1.8, dash: dash))
            .foregroundStyle(color)
            .accessibilityHidden(true)
        if selected || isolated || isBestTime {
            PointMark(x: x, y: y)
                .symbolSize(selected ? 45 : 24)
                .foregroundStyle(color)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func lapReadings(_ drivers: [HeatChartData.Driver], lap: Int) -> some View {
        let readings = drivers.compactMap { driver in
            segments(driver).lazy.flatMap(\.points).first { $0.lap == lap }.map {
                LapReading(driver: driver, point: $0)
            }
        }.sorted { ($0.point.value, $0.driver.colorIndex) < ($1.point.value, $1.driver.colorIndex) }
        let fastest = readings.first?.point.value
        if readings.isEmpty {
            Text("Нет отсечек на этом круге")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        ForEach(readings) { reading in
            let result = reading.point.result
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                pilotDot(reading.driver)
                VStack(alignment: .leading, spacing: 4) {
                    Text(reading.driver.name)
                    let notes = lapNotes(result)
                    if !notes.isEmpty {
                        Text(notes.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(metric == .position ? "P\(reading.point.value)" : ArchiveTime.formatted(reading.point.value))
                    if metric == .lapTime, let fastest, fastest < reading.point.value {
                        Text("+\(ArchiveTime.formatted(reading.point.value - fastest))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(String(localized: "До лучшего из выбранных \(ArchiveTime.formatted(reading.point.value - fastest))"))
                    }
                }
                .monospacedDigit()
            }
        }
    }

    private func lapNotes(_ result: LapResult) -> [String] {
        var notes = result.localizedLabels
        if metric == .position {
            if let time = result.time { notes.append(ArchiveTime.formatted(time)) }
            if let gap = result.gap { notes.append(String(localized: "\(gap) до лидера")) }
            if let interval = result.interval { notes.append(String(localized: "\(interval) до предыдущего")) }
        } else {
            if let position = result.position { notes.append("P\(position)") }
            let sectors = result.sectors.enumerated().compactMap { index, value in
                value.map { "S\(index + 1) \(ArchiveTime.formatted($0))" }
            }
            notes += sectors
        }
        if let stint = result.stint { notes.append(String(localized: "Стинт \(stint)")) }
        return notes
    }

    private var driverPicker: some View {
        NavigationStack {
            List {
                Button(hiddenDrivers.isEmpty ? String(localized: "Скрыть всех") : String(localized: "Показать всех")) {
                    hiddenDrivers = hiddenDrivers.isEmpty ? Set(data.drivers.map(\.id)) : []
                }
                ForEach(data.drivers) { driver in
                    let visible = !hiddenDrivers.contains(driver.id)
                    Toggle(isOn: Binding(get: { !hiddenDrivers.contains(driver.id) }, set: { show in
                        if show { hiddenDrivers.remove(driver.id) } else { hiddenDrivers.insert(driver.id) }
                    })) {
                        HStack(spacing: 10) {
                            pilotDot(driver)
                            Text(driver.name)
                            if let kart = driver.kart {
                                Text("№\(kart)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityValue(visible ? String(localized: "На графике") : String(localized: "Скрыт"))
                }
            }
            .navigationTitle("Пилоты на графике")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { showingDrivers = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func pilotDot(_ driver: HeatChartData.Driver) -> some View {
        Circle()
            .fill(driverColor(driver.colorIndex))
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }

    private func driverColor(_ index: Int) -> Color {
        Self.palette[index % Self.palette.count]
    }

    private static let palette: [Color] = [.accentColor, .blue, .purple, .green, .pink, .teal, .red, .indigo,
                                           .brown, .mint, .cyan, .yellow]

    private func lapBounds(_ points: [HeatChartData.Point]) -> ClosedRange<Int>? {
        guard let first = points.map(\.lap).min(), let last = points.map(\.lap).max() else { return nil }
        return first...last
    }

    private func currentLap(in bounds: ClosedRange<Int>) -> Int {
        min(max(selectedLap ?? max(bounds.lowerBound, 1), bounds.lowerBound), bounds.upperBound)
    }

    private func lapName(_ lap: Int) -> String { lap == 0 ? String(localized: "Старт") : String(localized: "Круг \(lap)") }

    private func lapTicks(_ bounds: ClosedRange<Int>) -> [Double] {
        ticks(bounds, intervals: 7).map(Double.init)
    }

    private func positionTicks(_ range: ClosedRange<Double>) -> [Double] {
        let first = Int(-range.upperBound.rounded())
        let last = Int(-range.lowerBound.rounded())
        return ticks(first...last, intervals: 9).reversed().map { -Double($0) }
    }

    private func ticks(_ bounds: ClosedRange<Int>, intervals: Double) -> [Int] {
        let step = max(1, Int(ceil(Double(bounds.upperBound - bounds.lowerBound) / intervals)))
        var values = Array(stride(from: bounds.lowerBound, through: bounds.upperBound, by: step))
        if values.last != bounds.upperBound { values.append(bounds.upperBound) }
        return values
    }

    private func yRange(_ points: [HeatChartData.Point]) -> ClosedRange<Double> {
        let values = points.map { metric.yValue($0.value) }
        let low = values.min() ?? 0
        let high = values.max() ?? 1
        let padding = metric == .position ? 0.45 : max(0.15, (high - low) * 0.06)
        return (low - padding)...(high + padding)
    }

    private struct LapReading: Identifiable {
        let driver: HeatChartData.Driver
        let point: HeatChartData.Point

        var id: Int { driver.id }
    }
}

struct LapPaceChart: View {
    let laps: [LapResult]

    var body: some View {
        let times = laps.compactMap(\.time).map { Double($0) / 1000 }
        let fastest = laps.compactMap(\.time).min()
        Chart(laps) { lap in
            if let number = lap.number, let time = lap.time {
                LineMark(x: .value(String(localized: "Круг"), number), y: .value(String(localized: "Секунды"), Double(time) / 1000))
                    .foregroundStyle(Color.accentColor)
                if time == fastest {
                    PointMark(x: .value(String(localized: "Круг"), number), y: .value(String(localized: "Секунды"), Double(time) / 1000))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .chartYScale(domain: ((times.min() ?? 0) - 0.25)...((times.max() ?? 1) + 0.25))
        .chartYAxis { AxisMarks(position: .leading) }
        .chartXAxisLabel(String(localized: "Круг"))
        .chartYAxisLabel(String(localized: "с"))
        .accessibilityLabel(String(localized: "Время чистых кругов в секундах"))
    }
}
