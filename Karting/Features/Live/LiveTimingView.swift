import SwiftUI

struct LiveTimingView: View {
    let scope: LiveTimingModel.Scope
    let isSelected: Bool
    let model: LiveTimingModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @State private var liveFavorites: [LiveFavoriteKey: ActivityBoxFavoritePilot] = [:]
    @State private var racePortraits: ActivityBoxRacePortraits?
    @State private var display: DriverDisplay.Request?
    @State private var choosingFavorite: ActivityBoxLivePilot?

    private var track: RaceTrack { scope.track }
    private var race: LiveRace? { model.scope == scope ? model.race : nil }
    private var isWatching: Bool { isSelected && scenePhase == .active }
    private var archiveHeatID: String? {
        isWatching && track != .drive && track != .primo && model.origin == .standard ? race?.id : nil
    }

    private struct PortraitRequest: Equatable {
        let track: RaceTrack
        let startedAt: Date
        let finished: Bool
    }

    private var portraitRequest: PortraitRequest? {
        guard isWatching, model.origin == .activityBox, scope.signedIntoActivityBox, let race, let start = race.startedAt,
              race.drivers.contains(where: { $0.activityBoxPersonID == nil && $0.kart != nil && $0.bestLap != nil }) else { return nil }
        return PortraitRequest(track: track, startedAt: start, finished: race.flag == .finished)
    }

    var body: some View {
        let raceHeading = race.map { RacePresentation.live($0, on: track, start: model.startedAt) }
        List {
            Section {
                if let race, let raceHeading {
                    if !raceHeading.title.isEmpty {
                        Text(raceHeading.title)
                            .font(.headline)
                    }
                    RaceStartRows(race: raceHeading)
                    if raceHeading.startedAt != nil, race.startedAt == nil {
                        DataSourceNotice(.publicArchive)
                    }
                }
                if let race, race.progress != nil {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let clock = model.connection == .connected ? context.date : model.lastPacketAt ?? context.date
                        if let progress = race.progress(at: clock) { Text(progress.formatted).monospacedDigit() }
                    }
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label(status(at: context.date), systemImage: model.connection == .connected ? "clock" : "wifi")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if model.scope == scope, let origin = model.origin {
                    DataSourceNotice(DataSource.live(on: track, origin: origin))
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
                    ForEach(race.drivers) { driver in
                        pilotRow(driver, race: race, showsLapProgress: showsLapProgress)
                    }
                }
            }

            if let race {
                Section("Актуальность данных") {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        VStack(spacing: 10) {
                            if let timing = race.latestTiming {
                                VStack(alignment: .leading, spacing: 4) {
                                    LabeledContent(timing.label.localizedResultText) {
                                        VStack(alignment: .trailing, spacing: 3) {
                                            Text(moscowDate(timing.date))
                                            if let age = age(of: timing.date, at: context.date) {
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
                            if let lastPacket = model.lastPacketAt, let age = age(of: lastPacket, at: context.date) {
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Экран пилота", systemImage: "speedometer") {
                    display = DriverDisplay.Request(target: nil)
                }
            }
        }
        .fullScreenCover(item: $display) { DriverDisplay(model: model, scope: scope, initial: $0.target) }
        .modifier(DebugOptionsToolbar(report: {
            await model.exportReport(for: scope, accounts: services.activityBoxAccounts)
        }))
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
        .task(id: portraitRequest) { [request = portraitRequest] in
            guard let request else { return }
            if let portraits = await services.activityBoxAccounts.racePortraits(on: request.track, startedAt: request.startedAt),
               !Task.isCancelled {
                racePortraits = portraits
            }
        }
    }

    @ViewBuilder
    private func pilotRow(_ driver: LiveDriver, race: LiveRace, showsLapProgress: Bool) -> some View {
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
        let row = LiveDriverRow(driver: driver, pilot: pilot, showsLapProgress: showsLapProgress,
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
            let reference = presentation(for: pilot).identity.activityBox
            let favorite = reference.map(library.isFavorite) ?? false
            Button {
                if let reference { library.toggleFavorite(reference) } else { choosingFavorite = pilot }
            } label: {
                Label(favorite ? String(localized: "Убрать из избранного") : String(localized: "В избранное"),
                      systemImage: favorite ? "star.slash" : "star")
            }
        }
    }

    private func presentation(for pilot: ActivityBoxLivePilot) -> PilotPresentation {
        let matchingRace = racePortraits?.track == pilot.track && race?.id == pilot.raceID && race?.startedAt == racePortraits?.startedAt
        return .resolve(name: pilot.name, on: pilot.track, library: library, personID: pilot.driver.activityBoxPersonID,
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
    let pilot: ActivityBoxLivePilot
    let presentation: PilotPresentation
    @Binding var favorite: ActivityBoxFavoritePilot?
    @Environment(PilotLibrary.self) private var library
    @State private var choosingFavorite = false

    var body: some View {
        let driver = pilot.driver
        let displayed = presentation.canOpenProfile ? presentation :
            .resolve(name: pilot.name, on: pilot.track, library: library, confirmed: favorite)
        let profile = displayed.identity.activityBox
        List {
            Section {
                PilotResultHeader(pilot: displayed, allowsSearch: true)
            }
            Section(pilot.raceName.isEmpty ? String(localized: "Заезд") : pilot.raceName) {
                LabeledContent("Трасса", value: pilot.track.name)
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
                let saved = profile.map(library.isFavorite) ?? false
                Button {
                    if let profile { library.toggleFavorite(profile) } else { choosingFavorite = true }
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

private struct LiveDriverRow: View {
    let driver: LiveDriver
    let pilot: PilotPresentation
    let showsLapProgress: Bool
    let lapStartedAt: Date?
    let lapDuration: TimeInterval?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(driver.position.map { String($0) } ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                ActivityBoxPortrait(pilot: pilot.identity.activityBox, size: 28)
                Text(pilot.name)
                    .fontWeight(.medium)
                if pilot.isMe { Text("Вы").font(.caption).foregroundStyle(.tint) }
                Spacer()
                if let kart = driver.kart {
                    Text("Карт №\(kart)")
                        .foregroundStyle(.secondary)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { stats }
                VStack(alignment: .leading, spacing: 4) { stats }
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            let previous = [driver.previousLap, driver.lapBeforePrevious].compactMap { $0 }
            if !previous.isEmpty {
                Text(String(localized: "До этого: \(previous.map(liveLapTime).joined(separator: " · "))"))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if driver.currentLapTime != nil || driver.sessionTime != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { timers }
                    VStack(alignment: .leading, spacing: 4) { timers }
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
            let pits = [driver.pitCount.map { String(localized: "Пит-стопов: \($0)") },
                        driver.pitTime.map { String(localized: "Время пит-стопа: \(ArchiveTime.formatted($0))") }].compactMap { $0 }
            if !pits.isEmpty {
                Text(pits.joined(separator: " · "))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let gap = driver.leaderGap {
                Text("\(gap.formatted) до лидера")
                    .font(.subheadline)
                    .monospacedDigit()
            }
            if let interval = driver.interval {
                Text("\(interval.formatted) до предыдущего")
                    .font(.subheadline)
                    .monospacedDigit()
            }
            if let stint = driver.stint, let number = stint.number, number > 0 {
                let info = [
                    String(localized: "Стинт \(number)"),
                    stint.laps.map { String(localized: "Кругов: \($0)") },
                    stint.averageLap.map { String(localized: "Средний: \(liveLapTime($0))") },
                    stint.bestLap.map { String(localized: "Лучший: \(liveLapTime($0))") }
                ].compactMap { $0 }
                Text(info.joined(separator: " · "))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if showsLapProgress {
                LiveLapProgressBar(startedAt: lapStartedAt, duration: lapDuration)
            }
        }
    }

    @ViewBuilder private var stats: some View {
        if let model = driver.kartModel { Text(model) }
        if let laps = driver.laps { Text("Кругов: \(laps)") }
        if let last = driver.lastLap { Text("Последний: \(liveLapTime(last))") }
        if let best = driver.bestLap { Text("Лучший: \(liveLapTime(best))") }
        if let average = driver.averageLap { Text("Средний: \(liveLapTime(average))") }
    }

    @ViewBuilder private var timers: some View {
        if let current = driver.currentLapTime { Text("На круге: \(ArchiveTime.formatted(current))") }
        if let session = driver.sessionTime { Text("В сессии: \(ArchiveTime.formatted(session))") }
    }
}

private struct LiveLapProgressBar: View {
    let startedAt: Date?
    let duration: TimeInterval?

    var body: some View {
        if let startedAt, let duration {
            TimelineView(.periodic(from: .now, by: 0.2)) { context in
                let elapsed = context.date.timeIntervalSince(startedAt)
                ProgressView(value: min(1, max(0, elapsed / duration)))
                    .accessibilityLabel(String(localized: "Оценка прогресса круга"))
            }
        } else {
            ProgressView(value: 0).accessibilityHidden(true)
        }
    }
}
