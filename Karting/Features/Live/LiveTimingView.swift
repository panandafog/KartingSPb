import SwiftUI

struct LiveTimingView: View {
    let scope: LiveTimingModel.Scope
    let isSelected: Bool
    let model: LiveTimingModel
    let monitor: PersonalRaceMonitor
    @State private var personalDisplay: PersonalRace?
    @State private var showingEngineerSettings = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @State private var liveFavorites: [LiveFavoriteKey: ActivityBoxFavoritePilot] = [:]
    private var racePortraits: ActivityBoxRacePortraits? { model.racePortraits }
    @State private var display: DriverDisplay.Request?
    @State private var choosingFavorite: ActivityBoxLivePilot?

    private var track: RaceTrack { scope.track }
    private var race: LiveRace? { model.scope == scope ? model.race : nil }
    private var isWatching: Bool { isSelected && scenePhase == .active }
    private var archiveHeatID: String? {
        isWatching && track != .drive && track != .primo && model.scope == scope ? model.archiveHeatID : nil
    }

    private var supplementalTrack: RaceTrack? {
        isWatching && model.scope == scope && model.origin == .activityBox ? track : nil
    }

    var body: some View {
        let raceHeading = race.map { RacePresentation.live($0, on: track, start: model.startedAt) }
        List {
            if let personal = monitor.current {
                Section {
                    Button {
                        monitor.startContinuation(for: personal)
                        personalDisplay = personal
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "speedometer").font(.title)
                            VStack(alignment: .leading) {
                                Text("Открыть экран пилота").font(.headline)
                                Text(personal.scope.track.clubName).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let kart = personal.state.kart { Text("#" + kart).font(.title2.bold()) }
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }
                    }
                    voiceControls
                    EngineerStatus()
                    if monitor.engineer.settings.enabled && monitor.engineer.settings.headphonesOnly {
                        EngineerAudioRoute(onlyWarnings: true)
                    }
                    #if DEBUG
                    if monitor.testPilot != nil {
                        Button("Остановить проверку", systemImage: "stop.circle") { monitor.stopPilotTest() }
                    }
                    #endif
                }
            } else if monitor.engineer.settings.enabled {
                Section("Гоночный инженер") {
                    EngineerStatus()
                    voiceControls
                }
            }
            Section {
                if let race, let raceHeading {
                    if !raceHeading.title.isEmpty {
                        Text(raceHeading.title)
                            .font(.headline)
                    }
                    RaceStartRows(race: raceHeading)
                    if raceHeading.startedAt != nil, raceHeading.startedAt != race.startedAt {
                        DataSourceNotice(.publicArchive)
                    }
                }
                if let race, race.progress != nil {
                    LiveClock(interval: 1) { date in
                        let clock = model.connection == .connected ? date : model.lastPacketAt ?? date
                        if let progress = race.progress(at: clock) { Text(progress.formatted).monospacedDigit() }
                    }
                }
                LiveClock(interval: 1) { date in
                    Label(status(at: date), systemImage: model.connection == .connected ? "clock" : "wifi")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if model.scope == scope, let origin = model.origin {
                    DataSourceNotice(DataSource.live(on: track, origin: origin))
                } else if track == .primo {
                    DataSourceNotice(.apexLive)
                }
            }

            if race == nil && (model.scope != scope || model.connection == .connecting) {
                Section("Результаты") { LoadingRows("Загрузка результатов…", .pilot) }
            }
            if track == .primo, race?.drivers.isEmpty != false {
                Section {
                    Link("Открыть на сайте", destination: URL(string: "https://www.apex-timing.com/live-timing/primo-karting/")!)
                }
            }

            if let race, let raceHeading, race.ranking != nil || !raceHeading.facts.isEmpty {
                Section("Заезд") {
                    if let ranking = race.ranking { Text(ranking.title) }
                    ForEach(raceHeading.facts) { LabeledContent($0.localizedLabel, value: $0.localizedValue) }
                }
            }

            if let race, !race.drivers.isEmpty {
                let showsLapProgress = isWatching && model.connection == .connected && race.supportsLapProgress(at: .now)
                Section("Результаты") {
                    let scales = LiveLapScales(race.drivers)
                    ForEach(race.drivers) { driver in
                        pilotRow(driver, race: race, showsLapProgress: showsLapProgress, scales: scales)
                    }
                }
            }

            if let race {
                Section("Актуальность данных") {
                    LiveClock(interval: 1) { date in
                        VStack(spacing: 10) {
                            if let timing = race.latestTiming {
                                VStack(alignment: .leading, spacing: 4) {
                                    LabeledContent(timing.label.localizedResultText) {
                                        VStack(alignment: .trailing, spacing: 3) {
                                            Text(moscowDate(timing.date))
                                            if let age = age(of: timing.date, at: date) {
                                                Text(age).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    if race.lastPassingAt == nil && race.lastSessionAt == nil {
                                        DataSourceNotice(.onDevice)
                                    } else if let origin = model.origin {
                                        DataSourceNotice(DataSource.live(on: track, origin: origin))
                                    }
                                }
                            } else if !race.drivers.isEmpty {
                                LabeledContent("Время отсечки", value: String(localized: "Нет данных"))
                            }
                            if let lastPacket = model.lastPacketAt, let age = age(of: lastPacket, at: date) {
                                VStack(alignment: .leading, spacing: 4) {
                                    LabeledContent("Пакет получен", value: age)
                                    DataSourceNotice(.onDevice)
                                }
                            }
                        }
                        .monospacedDigit()
                    }
                }
            }
        }
        .navigationTitle("Сейчас")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(isPresented: $showingEngineerSettings) {
            RaceEngineerSettings()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Экран пилота", systemImage: "speedometer") {
                    display = DriverDisplay.Request(target: nil)
                }
            }
        }
        .fullScreenCover(item: $personalDisplay) { personal in
            DriverDisplay(model: monitor.board(personal.scope.track), scope: personal.scope, initial: personal.target)
        }
        .fullScreenCover(item: $display) { DriverDisplay(model: model, scope: scope, initial: $0.target) }
        #if DEBUG
        .modifier(DebugOptionsToolbar(report: {
            await model.exportReport(for: scope, accounts: services.activityBoxAccounts)
        }))
        #endif
        .navigationDestination(for: LivePilotDestination.self) { destination in
            switch destination {
            case .timingProfile(let reference, let name):
                AnyView(PilotCardView(archive: Pilot(reference: reference, name: name)))
            case .activityBoxPilot(let pilot):
                ActivityBoxLivePilotView(pilot: pilot, presentation: presentation(for: pilot), favorite: favoriteBinding(for: pilot))
            }
        }
        .sheet(item: $choosingFavorite) { pilot in
            LivePilotFavoritePicker(pilot: pilot) { liveFavorites[LiveFavoriteKey(pilot)] = $0 }
        }
        .onChange(of: race?.id) { _, id in
            liveFavorites = liveFavorites.filter { $0.key.raceID == id }
        }
        .task(id: archiveHeatID) { [heatID = archiveHeatID] in
            if let heatID { await model.loadArchiveStart(heatID: heatID, track: track, archive: services.archive) }
        }
        .onChange(of: confirmedLinks, initial: true) { _, links in
            library.rememberConfirmed(links, on: track)
        }
    }

    private var voiceControls: some View {
        @Bindable var engineer = monitor.engineer
        return HStack(spacing: 12) {
            Toggle(isOn: Binding(get: { engineer.settings.enabled }, set: { enabled in
                engineer.settings.enabled = enabled
                if enabled, let race = monitor.current { monitor.startContinuation(for: race) }
            })) {
                Label {
                    Text("Голосовые объявления")
                } icon: {
                    Image(systemName: engineer.settings.enabled ? "speaker.wave.2.fill" : "speaker.slash")
                        .foregroundStyle(engineer.settings.enabled ? Color.accentColor : .secondary)
                }
            }
            .tint(Color.accentColor)
            Divider().frame(height: 24)
            Button {
                showingEngineerSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Настройки голосовых объявлений")
        }
    }

    @ViewBuilder
    private func pilotRow(_ driver: LiveDriver, race: LiveRace, showsLapProgress: Bool, scales: LiveLapScales) -> some View {
        let destination = driver.pilotDestination(on: track, origin: model.origin, raceName: race.name,
                                                  observedAt: model.lastPacketAt, raceID: race.id)
        let name = driver.name.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Без имени")
        let pilot: PilotPresentation = switch destination {
        case .timingProfile(let reference, _):
            .resolve(name: name, on: track, library: library, archive: Pilot(reference: reference, name: driver.name))
        case .activityBoxPilot(let pilot):
            presentation(for: pilot)
        case nil:
            .resolve(name: name, on: track, library: library)
        }
        let row = LiveDriverRow(scales: scales, driver: driver, pilot: pilot, showsLapProgress: showsLapProgress,
                                lapStartedAt: driver.lapStartedAt ?? model.initialLapStarts[driver.id],
                                lapDuration: driver.estimatedLapDuration ?? model.typicalLapDuration)
        Group {
            if track == .primo, let reference = PrimoLiveDriverReference(raceID: race.id, driverID: driver.id) {
                NavigationLink {
                    PrimoLiveDriverView(reference: reference, driver: driver, model: model)
                } label: { row }
            } else if let destination {
                NavigationLink(value: destination) { row }
            } else {
                row
            }
        }
        .contextMenu {
            Button("Экран пилота", systemImage: "speedometer") {
                display = DriverDisplay.Request(target: DriverDisplayTarget(driver: driver, race: race, origin: model.origin))
            }
            if let destination { favoriteMenu(for: destination) }
        }
    }

    @ViewBuilder
    private func favoriteMenu(for destination: LivePilotDestination) -> some View {
        switch destination {
        case .timingProfile(let reference, let name):
            let favorite = library.isFavorite(reference)
            Button {
                library.toggleFavorite(Pilot(reference: reference, name: name))
            } label: {
                Label(favorite ? String(localized: "Убрать из избранного") : String(localized: "В избранное"),
                      systemImage: favorite ? "star.slash" : "star")
            }
        case .activityBoxPilot(let pilot):
            let identity = presentation(for: pilot).identity
            let favorite = library.isFavorite(identity)
            Button {
                if !library.toggleLiveFavorite(identity) { choosingFavorite = pilot }
            } label: {
                Label(favorite ? String(localized: "Убрать из избранного") : String(localized: "В избранное"),
                      systemImage: favorite ? "star.slash" : "star")
            }
        }
    }

    private var confirmedLinks: [PilotLink] {
        guard supplementalTrack != nil, scope.signedIntoActivityBox, let race else { return [] }
        let portraits = racePortraits
        return race.drivers.compactMap { driver in
            guard let archive = model.links.pilot(for: driver, in: race.id), let name = driver.name else { return nil }
            let direct = ActivityBoxPilotIdentity.id(driver.activityBoxPersonID)
            let ranked = portraits?.pilot(name: name, kart: driver.kart, bestLap: driver.bestLap)
            guard let id = direct ?? ranked?.id, ranked == nil || ranked?.id == id else { return nil }
            return PilotLink(archive: archive, activityBox: ActivityBoxFavoritePilot(track: track, id: id, name: name))
        }
    }

    private func presentation(for pilot: ActivityBoxLivePilot) -> PilotPresentation {
        let current = pilot.track == track && race?.id == pilot.raceID && model.scope == scope
        let matchingRace = current && racePortraits?.track == pilot.track
        let archive = current ? model.links.pilot(for: pilot.driver, in: pilot.raceID) : nil
        return .resolve(name: pilot.name, on: pilot.track, library: library, archive: archive,
                        personID: pilot.driver.activityBoxPersonID,
                        confirmed: liveFavorites[LiveFavoriteKey(pilot)], racePortraits: matchingRace ? racePortraits : nil,
                        kart: pilot.driver.kart, bestLap: pilot.driver.bestLap)
    }

    private func favoriteBinding(for pilot: ActivityBoxLivePilot) -> Binding<ActivityBoxFavoritePilot?> {
        let key = LiveFavoriteKey(pilot)
        return Binding(get: { liveFavorites[key] }, set: { liveFavorites[key] = $0 })
    }

    private func status(at date: Date) -> String {
        guard model.scope == scope else { return String(localized: "Подключаемся…") }
        return switch model.connection {
        case .connecting: String(localized: "Подключаемся…")
        case .reconnecting: String(localized: "Переподключаемся…")
        case .connected:
            switch model.race?.phase(at: date) ?? .waiting {
            case .waiting: String(localized: "Ожидаем заезд")
            case .snapshot: String(localized: "Новых кругов пока нет")
            case .running:
                if model.origin == .activityBox {
                    String(localized: "Заезд идёт")
                } else {
                    String(localized: "Поступают новые круги")
                }
            case .warmup: String(localized: "Прогрев")
            case .paused: String(localized: "Заезд на паузе")
            case .stopped: String(localized: "Заезд остановлен")
            case .finished: String(localized: "Заезд завершён")
            }
        }
    }

    private func moscowDate(_ date: Date, time: Date.FormatStyle.TimeStyle = .standard) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: time, timeZone: ArchiveTime.moscow))
    }

    private func age(of date: Date, at now: Date) -> String? {
        let interval = now.timeIntervalSince(date)
        guard interval >= -5 else { return nil }
        let seconds = Int(max(0, interval))
        if seconds < 1 { return String(localized: "только что") }
        let minutes = seconds / 60
        let hours = minutes / 60
        if hours >= 24 { return String(localized: "\(hours / 24) д \(hours % 24) ч назад") }
        if hours > 0 { return String(localized: "\(hours) ч \(minutes % 60) мин назад") }
        if minutes > 0 { return String(localized: "\(minutes) мин \(seconds % 60) сек назад") }
        return String(localized: "\(seconds) сек назад")
    }

}

private struct ActivityBoxLivePilotView: View {
    @Environment(\.demo) private var demo
    let pilot: ActivityBoxLivePilot
    let presentation: PilotPresentation
    @Binding var favorite: ActivityBoxFavoritePilot?
    @Environment(PilotLibrary.self) private var library
    @State private var choosingFavorite = false

    var body: some View {
        let driver = pilot.driver
        let displayed = presentation.canOpenProfile ? presentation :
            .resolve(name: pilot.name, on: pilot.track, library: library, confirmed: favorite)
        List {
            Section {
                PilotResultHeader(pilot: displayed, allowsSearch: true)
                if displayed.identity.archive != nil { DataSourceNotice(.publicArchive) }
            }
            Section(pilot.raceName.isEmpty ? String(localized: "Заезд") : pilot.raceName) {
                LabeledContent("Трасса", value: demo.name(for: pilot.track))
                if let observedAt = pilot.observedAt {
                    LabeledContent("Пакет табло (МСК)", value: observedAt.formatted(ArchiveTime.displayClock)).monospacedDigit()
                    DataSourceNotice(.onDevice)
                }
            }
            Section("Результат по табло Activity Box") {
                DataSourceNotice(.activityBoxLive)
                if let position = driver.position { LabeledContent("Место", value: String(position)) }
                if let kart = driver.kart { LabeledContent("Карт", value: kart) }
                if let laps = driver.laps { LabeledContent("Кругов", value: String(laps)) }
                lap(String(localized: "Последний круг"), driver.lastLap)
                lap(String(localized: "Лучший круг"), driver.bestLap)
                lap(String(localized: "Средний круг"), driver.averageLap)
                if let gap = driver.leaderGap { LabeledContent("До лидера", value: gap.formatted).monospacedDigit() }
                if let interval = driver.interval { LabeledContent("До предыдущего", value: interval.formatted).monospacedDigit() }
            }
        }
        .navigationTitle("Результат по табло")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                let saved = library.isFavorite(displayed.identity)
                Button {
                    if !library.toggleLiveFavorite(displayed.identity) { choosingFavorite = true }
                } label: {
                    Label(saved ? String(localized: "Убрать из избранного") : String(localized: "В избранное"),
                          systemImage: saved ? "star.fill" : "star")
                }
            }
        }
        .sheet(isPresented: $choosingFavorite) {
            LivePilotFavoritePicker(pilot: pilot) { favorite = $0 }
        }
    }

    @ViewBuilder
    private func lap(_ label: String, _ time: Int?) -> some View {
        if let time { LabeledContent(label, value: liveLapTime(time)).monospacedDigit() }
    }
}

private struct LiveFavoriteKey: Hashable {
    let raceID: String?
    let driverID: String
    let name: String

    init(_ pilot: ActivityBoxLivePilot) {
        raceID = pilot.raceID
        driverID = pilot.driver.id
        name = pilot.name
    }
}

private struct LivePilotFavoritePicker: View {
    let pilot: ActivityBoxLivePilot
    let onSelect: (ActivityBoxFavoritePilot) -> Void
    @Environment(PilotLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            let title = String(localized: "Добавить в избранное")
            ActivityBoxPilotDirectoryView(track: pilot.track, initialSearch: pilot.name, selectionTitle: title) { reference in
                if !library.isFavorite(reference) { library.toggleFavorite(reference) }
                onSelect(reference)
                dismiss()
            }
            .navigationTitle("Выбрать профиль пилота")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
            }
        }
    }
}

private extension PilotLibrary {
    func isFavorite(_ identity: PilotIdentity) -> Bool {
        identity.activityBox.map(isFavorite) ?? identity.archive.map { isFavorite($0.reference) } ?? false
    }

    func toggleLiveFavorite(_ identity: PilotIdentity) -> Bool {
        if let box = identity.activityBox {
            toggleFavorite(box)
        } else if let archive = identity.archive {
            toggleFavorite(archive)
        } else {
            return false
        }
        return true
    }
}

/// Keep the replay clock still while FramePilot checks for matching frames.
struct LiveClock<Content: View>: View {
    let interval: TimeInterval
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        if StoreScene.selected == .live {
            content(StoreScene.replayTime)
        } else {
            clock
        }
        #else
        clock
        #endif
    }

    private var clock: some View {
        TimelineView(.periodic(from: .now, by: interval)) { content($0.date) }
    }
}
