import KartingCore
import SwiftUI

enum DisplayLayout: String, CaseIterable {
    case classic, focus, split, chase, pace, grid, endurance, qualifying, finish

    static let driving = allCases.filter { $0 != .finish }

    var choices: [DisplayField] {
        DisplayField.allCases.filter { self == .finish ? $0 != .progress : $0 != .raceBest && $0 != .raceDelta }
    }

    var title: LocalizedStringKey {
        switch self {
        case .finish: "Результаты на финише"
        case .classic: "Классический"
        case .focus: "Один показатель"
        case .split: "Два показателя"
        case .chase: "Борьба за позицию"
        case .pace: "Динамика темпа"
        case .grid: "Сетка"
        case .endurance: "Длинный заезд"
        case .qualifying: "Квалификация"
        }
    }

    var defaults: [DisplayField] {
        switch self {
        case .finish: [.position, .best, .average, .raceBest]
        case .classic: []
        case .focus: [.last]
        case .split: [.last, .delta]
        case .chase: [.position, .interval, .leader, .last]
        case .pace: [.delta, .last, .previous, .average]
        case .grid: [.position, .last, .best, .leader, .delta, .average]
        case .endurance: [.progress, .laps, .position, .average, .pits]
        case .qualifying: [.best, .toBest, .last]
        }
    }

    var fieldsKey: String { "driverDisplay.fields." + rawValue }

    func fields(_ stored: String) -> [DisplayField] {
        let fields = stored.split(separator: ",").compactMap { DisplayField(rawValue: String($0)) }
        guard fields.count == defaults.count, Set(fields).count == fields.count,
              fields.allSatisfy(choices.contains) else { return defaults }
        return fields
    }
}

enum DisplayField: String, CaseIterable {
    case last, best, previous, average, delta, toBest, position, laps, progress, leader, interval, kart, pits, raceBest, raceDelta

    var title: LocalizedStringKey {
        switch self {
        case .raceBest: "Лучший круг заезда"
        case .raceDelta: "Отставание от лучшего круга заезда"
        case .last: "Последний круг"
        case .best: "Лучший круг"
        case .previous: "Предыдущий круг"
        case .average: "Средний круг"
        case .delta: "К предыдущему"
        case .toBest: "К лучшему кругу"
        case .position: "Место"
        case .laps: "Круги"
        case .progress: "Ход заезда"
        case .leader: "До лидера"
        case .interval: "До впереди идущего"
        case .kart: "Номер карта"
        case .pits: "Пит-стопы"
        }
    }
}

struct DisplayReadings {
    let driver: LiveDriver
    let previous: Int?
    let progress: LiveRace.Progress?
    let highlight: Color?
    var raceBest: Int?

    static func finish(driver: LiveDriver, race: LiveRace, previous: Int?) -> Self {
        let fastest = race.drivers.compactMap(\.bestLap).filter { $0 > 0 }.min()
        return Self(driver: driver, previous: previous, progress: nil, highlight: nil, raceBest: fastest)
    }

    static let sample = Self(
        driver: LiveDriver(id: "sample", position: 3, kart: "17", laps: 12, lastLap: 32845, bestLap: 32610,
                           leaderGap: .milliseconds(2420), interval: .milliseconds(375), averageLap: 33190, pitCount: 1),
        previous: 33070, progress: .remainingTime(seconds: 294), highlight: nil, raceBest: 32206
    )

    func label(_ field: DisplayField) -> LocalizedStringKey {
        guard field == .progress, let progress else { return field.title }
        switch progress {
        case .elapsed: return "Прошло"
        case .remainingTime: return "До финиша"
        case .remainingLaps: return "Осталось кругов"
        }
    }

    func value(_ field: DisplayField) -> (String, Color)? {
        func time(_ value: Int?, color: Color = .white) -> (String, Color)? {
            guard let value, value > 0 else { return nil }
            return (liveLapTime(value), color)
        }
        switch field {
        case .raceBest: return time(raceBest, color: .mint)
        case .raceDelta:
            guard let raceBest, let best = driver.bestLap, best >= raceBest else { return nil }
            return ((best == raceBest ? "" : "+") + liveLapTime(best - raceBest), .white)
        case .last: return time(driver.lastLap, color: highlight ?? .white)
        case .best: return time(driver.bestLap, color: .accentColor)
        case .previous: return time(previous)
        case .average: return time(driver.averageLap)
        case .delta, .toBest:
            guard let last = driver.lastLap, last > 0,
                  let reference = field == .delta ? previous : driver.bestLap, reference > 0 else { return nil }
            let delta = last - reference
            let sign = delta < 0 ? "−" : delta > 0 ? "+" : ""
            return (sign + liveLapTime(abs(delta)), delta < 0 ? .green : delta > 0 ? .red : .white)
        case .position:
            guard let place = driver.position, place > 0 else { return nil }
            return ("P\(place)", .accentColor)
        case .laps: return driver.laps.map { (String($0), .white) }
        case .progress:
            guard let progress else { return nil }
            switch progress {
            case .elapsed(let seconds), .remainingTime(let seconds): return (progress.clock(seconds), .accentColor)
            case .remainingLaps(let count, _): return (String(count), .accentColor)
            }
        case .leader: return driver.leaderGap.map { ($0.formatted, .white) }
        case .interval: return driver.interval.map { ($0.formatted, .white) }
        case .kart:
            guard let kart = driver.kart, !kart.isEmpty else { return nil }
            return ("№ " + kart, .white)
        case .pits: return driver.pitCount.map { (String($0), .white) }
        }
    }
}

struct DisplayPanel: View {
    let layout: DisplayLayout
    let readings: DisplayReadings
    @AppStorage private var stored: String

    init(layout: DisplayLayout, readings: DisplayReadings) {
        self.layout = layout
        self.readings = readings
        _stored = AppStorage(wrappedValue: "", layout.fieldsKey)
    }

    var body: some View {
        let selected = layout.fields(stored).filter { readings.value($0) != nil }
        VStack(spacing: 0) {
            if layout == .finish {
                let fallback = (layout.defaults + [.last, .laps, .kart]).filter { readings.value($0) != nil }.prefix(4)
                panel(selected.isEmpty ? Array(fallback) : selected)
                HStack(spacing: 10) {
                    Image(systemName: "flag.checkered")
                    Text("Финиш").textCase(.uppercase).tracking(2)
                    Image(systemName: "flag.checkered").scaleEffect(x: -1, y: 1)
                }
                .font(.system(.headline, design: .rounded, weight: .bold))
                .foregroundStyle(Color.accentColor)
                .padding(.bottom, 6)
            } else {
                panel(selected)
            }
        }
        .background(.black)
    }

    private func panel(_ fields: [DisplayField]) -> some View {
        GeometryReader { proxy in
            let vertical = proxy.size.width < proxy.size.height
            let unit = min(proxy.size.width, proxy.size.height)
            let gap = unit * 0.03
            let across = vertical ? AnyLayout(VStackLayout(spacing: gap)) : AnyLayout(HStackLayout(spacing: gap))
            let down = vertical ? AnyLayout(HStackLayout(spacing: gap)) : AnyLayout(VStackLayout(spacing: gap))
            Group {
                if fields.isEmpty {
                    if layout == .finish {
                        Text(readings.driver.name ?? "").font(.title.bold())
                    } else {
                        Text("Ожидание показателей").foregroundStyle(.secondary)
                    }
                } else if fields.count <= 2 {
                    across { cells(fields) }
                } else if layout == .grid || layout == .finish {
                    let middle = (fields.count + 1) / 2
                    down {
                        across { cells(Array(fields.prefix(middle))) }
                        across { cells(Array(fields.dropFirst(middle))) }
                    }
                } else if layout == .chase || layout == .qualifying {
                    across {
                        cells(Array(fields.prefix(1)))
                            .frame(width: vertical ? nil : proxy.size.width * 0.55,
                                   height: vertical ? proxy.size.height * 0.55 : nil)
                        down { cells(Array(fields.dropFirst())) }
                    }
                } else {
                    VStack(spacing: gap) {
                        cells(Array(fields.prefix(1))).frame(height: proxy.size.height * 0.56)
                        HStack(spacing: gap) { cells(Array(fields.dropFirst())) }
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .padding(8)
        .foregroundStyle(.white)
        .background(.black)
    }

    private func cells(_ fields: [DisplayField]) -> some View {
        ForEach(fields, id: \.self) { field in
            if let (value, tint) = readings.value(field) {
                GeometryReader { proxy in
                    let size = proxy.size
                    let label = min(size.height * 0.18, size.width * 0.105)
                    VStack(spacing: 0) {
                        Text(readings.label(field)).font(.system(size: label, weight: .semibold)).foregroundStyle(Color.gray)
                        Text(verbatim: value).foregroundStyle(tint)
                            .font(.system(size: size.height * 0.59, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    .lineLimit(1).minimumScaleFactor(0.08)
                    .padding(.horizontal, size.width * 0.035)
                    .frame(width: size.width, height: size.height)
                    .background(Color(white: 0.075), in: RoundedRectangle(cornerRadius: min(16, size.height * 0.1)))
                }
            }
        }
    }
}
