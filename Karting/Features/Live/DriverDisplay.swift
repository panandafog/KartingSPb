import KartingCore
import SwiftUI

struct DriverDisplayTarget {
    let raceID: String?
    let raceName: String
    let origin: LiveTimingOrigin?
    let driverID: String
    let kart: String?

    init(driver: LiveDriver, race: LiveRace, origin: LiveTimingOrigin?) {
        raceID = race.id
        raceName = race.name
        self.origin = origin
        driverID = driver.id
        kart = driver.kart
    }

    func resolve(_ race: LiveRace?, origin: LiveTimingOrigin?) -> LiveDriver? {
        guard self.origin == origin, let race, race.id == raceID, raceID != nil || race.name == raceName else { return nil }
        if driverID.hasPrefix("kart:") {
            guard let kart, !kart.isEmpty else { return nil }
            let matches = race.drivers.filter { $0.kart == kart }
            return matches.count == 1 ? matches.first : nil
        }
        let matches = race.drivers.filter { $0.id == driverID }
        return matches.count == 1 ? matches.first : nil
    }
}

struct DriverDisplayLaps {
    private(set) var laps: Int?
    private(set) var last: Int?
    private(set) var previous: Int?
    private(set) var passing: Date?
    private(set) var record = false
    private var best: Int?

    var delta: Int? {
        guard let last, let previous else { return nil }
        return last - previous
    }

    mutating func update(_ driver: LiveDriver?, at now: Date) {
        guard let driver else { self = Self(); return }
        let time = driver.lastLap.flatMap { $0 > 0 ? $0 : nil }
        let supplied = driver.previousLap.flatMap { $0 > 0 ? $0 : nil }
        if let count = driver.laps, let laps, count > laps, count - laps == 1 {
            previous = supplied ?? last
            passing = time == nil ? nil : now
            record = time.map { current in best.map { current < $0 } ?? false } ?? false
        } else if driver.laps != laps || time != last {
            previous = supplied
            passing = nil
            record = false
        } else if let supplied {
            previous = supplied
        }
        last = time
        laps = driver.laps
        best = driver.bestLap
    }
}

struct DriverDisplay: View {
    struct Request: Identifiable {
        let id = UUID()
        let target: DriverDisplayTarget?
    }

    let model: LiveTimingModel
    let scope: LiveTimingModel.Scope
    @Environment(\.appServices) private var services
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var target: DriverDisplayTarget?
    @State private var pendingKart = ""
    @State private var waitingKart: String?
    @State private var laps = DriverDisplayLaps()
    @AppStorage(DriverPreferences.layoutKey) private var layout = DisplayLayout.classic
    @AppStorage(DriverPreferences.landscapeKey) private var landscape = true
    @State private var controls = true
    @State private var previousIdleSetting: Bool?

    init(model: LiveTimingModel, scope: LiveTimingModel.Scope, initial: DriverDisplayTarget?) {
        self.model = model
        self.scope = scope
        _target = State(initialValue: initial)
    }

    private var race: LiveRace? { model.scope == scope ? model.race : nil }
    private var driver: LiveDriver? { target?.resolve(race, origin: model.origin) }
    private var choosing: Bool { target == nil && waitingKart == nil }

    var body: some View {
        NavigationStack {
            Group {
                if choosing {
                    picker
                } else {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        GeometryReader { proxy in
                            let size = proxy.size
                            let sideways = landscape && size.width < size.height
                            dashboard(at: context.date)
                                .frame(width: sideways ? size.height : size.width, height: sideways ? size.width : size.height)
                                .rotationEffect(.degrees(sideways ? 90 : 0))
                                .position(x: size.width / 2, y: size.height / 2)
                        }
                    }
                    .background(Color.black.ignoresSafeArea())
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { dismiss() }
                    .onTapGesture { controls.toggle() }
                    .ignoresSafeArea(.container, edges: .top)
                    .toolbarBackground(.hidden, for: .navigationBar)
                    .preferredColorScheme(.dark)
                }
            }
            .navigationTitle(choosing ? String(localized: "Экран пилота") : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть", systemImage: "xmark") { dismiss() }
                }
                if !choosing, race?.flag != .finished {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Picker("Макет", selection: $layout) {
                                ForEach(DisplayLayout.driving, id: \.self) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                        } label: {
                            Label("Макет", systemImage: "rectangle.3.group")
                        }
                    }
                }
                if !choosing {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Выбрать пилота", systemImage: "person.2") {
                            target = nil
                            waitingKart = nil
                            laps = DriverDisplayLaps()
                        }
                    }
                }
            }
            #if DEBUG
            .modifier(DebugOptionsToolbar(report: { await debugInfo() }, allowsSaving: true))
            #endif
            .toolbar(controls || choosing ? .visible : .hidden, for: .navigationBar)
        }
        .background(DriverDisplayOrientation(landscape: landscape && !choosing))
        .statusBarHidden(!choosing)
        .onChange(of: driver, initial: true) { _, value in laps.update(value, at: .now) }
        .onChange(of: race) { _, _ in matchKart() }
        .onChange(of: model.connection) { _, connection in
            if connection != .connected {
                laps = DriverDisplayLaps()
            } else {
                laps.update(driver, at: .now)
            }
        }
        .onChange(of: scenePhase == .active && !choosing, initial: true) { _, active in
            if active {
                previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else {
                restoreIdleTimer()
            }
        }
        .onDisappear { restoreIdleTimer() }
        .task(id: target?.driverID) {
            guard !choosing, controls else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { controls = false }
        }
    }

    private func restoreIdleTimer() {
        if let previousIdleSetting {
            UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
            self.previousIdleSetting = nil
        }
    }

    private var picker: some View {
        List {
            Section {
                HStack {
                    TextField("Номер карта", text: $pendingKart).keyboardType(.numbersAndPunctuation)
                    Button("Открыть") {
                        waitingKart = pendingKart.trimmingCharacters(in: .whitespacesAndNewlines)
                        controls = false
                        matchKart()
                    }
                    .disabled(pendingKart.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } footer: {
                Text("Касание показывает меню. Двойное касание закрывает экран пилота.")
            }
            if let race, !race.drivers.isEmpty {
                Section(race.name) {
                    ForEach(race.drivers) { row in
                        Button {
                            target = DriverDisplayTarget(driver: row, race: race, origin: model.origin)
                        } label: {
                            HStack {
                                if let kart = row.kart, !kart.isEmpty { Text("№ \(kart)").bold() }
                                if let name = row.name { Text(name).foregroundStyle(.primary) }
                                Spacer()
                                if let position = row.position { Text("P\(position)").foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func matchKart() {
        guard let waitingKart, let race, race.flag != .finished else { return }
        let matches = race.drivers.filter { $0.kart?.caseInsensitiveCompare(waitingKart) == .orderedSame }
        guard matches.count == 1, let row = matches.first else { return }
        target = DriverDisplayTarget(driver: row, race: race, origin: model.origin)
        self.waitingKart = nil
    }

    private func status(at date: Date) -> String? {
        guard model.connection == .connected else { return String(localized: "Нет связи") }
        guard let race, driver != nil else {
            if let waitingKart { return String(localized: "Ожидание карта № \(waitingKart)") }
            return String(localized: "Пилот отсутствует на табло")
        }
        switch race.phase(at: date) {
        case .finished: return String(localized: "Финиш")
        case .paused: return String(localized: "Заезд на паузе")
        case .stopped: return String(localized: "Заезд остановлен")
        case .waiting: return String(localized: "Ожидаем заезд")
        default:
            if let packet = model.lastPacketAt, date.timeIntervalSince(packet) > 60 {
                return String(localized: "Нет свежих данных")
            }
            return nil
        }
    }

    private func dashboard(at date: Date) -> some View {
        GeometryReader { proxy in
            let message = status(at: date)
            let latest = laps.passing.map { date.timeIntervalSince($0) < 4 } == true && message == nil
            let tint: Color = laps.record ? .accentColor : (laps.delta ?? 0) < 0 ? .green : (laps.delta ?? 0) > 0 ? .red : .white
            if model.connection == .connected, let race, race.phase(at: date) == .finished, let driver {
                VStack(spacing: 0) {
                    if let origin = model.origin { DataSourceNotice(DataSource.live(on: scope.track, origin: origin)) }
                    DisplayPanel(layout: .finish, readings: .finish(driver: driver, race: race, previous: laps.previous))
                }
            } else if layout != .classic, message == nil, let driver {
                VStack(spacing: 0) {
                    if let origin = model.origin { DataSourceNotice(DataSource.live(on: scope.track, origin: origin)) }
                    DisplayPanel(layout: layout, readings: DisplayReadings(
                        driver: driver, previous: laps.previous, progress: race?.progress(at: date), highlight: latest ? tint : nil
                    ))
                    .id(layout)
                }
            } else {
                classic(at: date, size: proxy.size, message: message, latest: latest, tint: tint)
            }
        }
    }

    private func classic(at date: Date, size: CGSize, message: String?, latest: Bool, tint: Color) -> some View {
        let width = size.width
        let height = size.height
        let unit = min(width / 18, height / 8.5)
        return VStack(spacing: 0) {
            HStack {
                if let kart = driver?.kart, !kart.isEmpty {
                    Text("№ \(kart)").foregroundStyle(Color.accentColor)
                } else if let name = driver?.name { Text(name) }
                Spacer()
                if let count = driver?.laps { Text("Кругов: \(count)") }
                Spacer()
                if message == nil, let progress = race?.progress(at: date) { Text(progress.formatted) }
            }
            .font(.system(size: unit * 0.62, weight: .semibold)).foregroundStyle(.secondary)
            if let origin = model.origin { DataSourceNotice(DataSource.live(on: scope.track, origin: origin)) }
            Spacer(minLength: 0)
            if let message {
                Text(message).foregroundStyle(Color.accentColor).font(.system(size: unit, weight: .bold))
            } else if let last = laps.last {
                Text(latest && laps.record ? "Личный рекорд заезда" : "Последний круг")
                    .font(.system(size: unit * 0.55, weight: .semibold)).foregroundStyle(.secondary)
                Text(verbatim: liveLapTime(last))
                    .font(.system(size: min(width * 0.29, height * 0.45), weight: .bold))
                    .foregroundStyle(latest ? tint : .white)
            } else if let name = driver?.name, !name.isEmpty {
                Text(name).font(.system(size: unit * 1.6, weight: .bold))
            } else if let kart = driver?.kart, !kart.isEmpty {
                Text("№ \(kart)").font(.system(size: unit * 1.6, weight: .bold))
            }
            Spacer(minLength: 0)
            HStack(spacing: unit * 0.6) {
                if let best = driver?.bestLap, best > 0 {
                    metric("Лучший круг", liveLapTime(best), unit)
                }
                if let delta = laps.delta, message == nil {
                    metric("К предыдущему", (delta < 0 ? "−" : delta > 0 ? "+" : "") + liveLapTime(abs(delta)), unit)
                        .foregroundStyle(delta < 0 ? Color.green : delta > 0 ? .red : .white)
                }
                if let position = driver?.position, position > 0 {
                    metric("Место", "P\(position)", unit)
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.35).monospacedDigit()
        .padding(.horizontal, unit * 0.6).padding(.vertical, unit * 0.35)
        .frame(width: width, height: height)
    }

    private func metric(_ title: LocalizedStringKey, _ value: String, _ unit: CGFloat) -> some View {
        VStack {
            Text(title).font(.system(size: unit * 0.52, weight: .medium)).foregroundStyle(Color.gray)
            Text(verbatim: value).font(.system(size: unit * 1.18, weight: .bold))
        }
        .frame(maxWidth: .infinity)
    }

    #if DEBUG
    private func debugInfo() async -> String {
        let row = driver
        let stats = [row?.position, row?.laps, row?.lastLap, laps.previous, row?.bestLap, laps.delta]
            .map { $0.map(String.init) ?? "-" }.joined(separator: ", ")
        return [
            "Driver Display · matched: \(row != nil) · waiting for kart: \(waitingKart != nil)",
            "Position, laps, last ms, previous ms, best ms, delta ms: \(stats)",
            "Kart available: \(row?.kart != nil) · progress: \(race?.progress != nil)",
            "Last observed crossing: \(laps.passing?.formatted(.iso8601) ?? "-")",
            await model.exportReport(for: scope, accounts: services.activityBoxAccounts)
        ].joined(separator: "\n")
    }
    #endif
}
