import KartingCore
import SwiftUI

struct PilotDetailsView: View {
    var archive: Pilot?
    var box: ActivityBoxFavoritePilot?
    var initialDetails: PilotCardDetails?
    var raceStart: Date?
    var isPersonalProfile = false
    var onMarkedAsMe: (() -> Void)?
    var selectionTitle = String(localized: "Связать этот профиль")
    var onSelect: (() -> Void)?
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @Environment(TabSnapshots.self) private var snapshots
    @State private var loader = PilotArchiveLoader()
    @State private var loaded: PilotCardDetails?
    @State private var message: String?
    @State private var retry = 0
    @State private var archiveRetry = 0
    @State private var filter = ProgressFilter()

    private var initial: PilotCardDetails? {
        guard let box, let initialDetails, initialDetails.pilot.track == box.track, initialDetails.pilot.id == box.id else { return nil }
        return initialDetails
    }

    private var details: PilotCardDetails? { loaded ?? initial }
    private var name: String {
        details?.pilot.name ?? box?.name ?? loader.profile?.name ?? archive?.displayName ?? String(localized: "Пилот")
    }

    private var subtitle: String? {
        let names = [loader.profile?.name, archive?.name, archive?.nickname]
        return names.compactMap { $0 }.first { !$0.isEmpty && $0.caseInsensitiveCompare(name) != .orderedSame }
    }

    var body: some View {
        let appearances = (initial?.appearances ?? []) + (loaded?.appearances ?? [])
        let entries = loader.history.entries(victories: details?.victories ?? [], appearances: appearances)
        List {
            if let onSelect { Button(selectionTitle, action: onSelect) }
            Section {
                ProfileHeader(name: name, subtitle: subtitle) { size in
                    ActivityBoxPortrait(pilot: box, size: size, fallbackName: name, showsSource: true, allowsPreview: true)
                }
            }
            if let archive {
                archiveSections(archive, points: entries.compactMap(\.point))
            }
            if let box { activitySections(box) }
            PilotHistorySection(archive: archive, box: box, loader: loader, entries: entries,
                                isPersonal: isPersonalProfile, hasDetails: details != nil)
            identifiers
        }
        .navigationTitle(isPersonalProfile ? String(localized: "Профиль") : name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: archiveRetry) {
            if let archive {
                await loader.load(archive, services: services, library: library, preview: onSelect == nil,
                                  snapshots: isPersonalProfile ? snapshots : nil)
            }
        }
        .task(id: retry) {
            guard let box, onSelect == nil else { return }
            if initial == nil || initial?.kind == .ranking || initial?.appearances.isEmpty == false {
                await loadActivityBox(box)
            }
            if archive == nil { await details?.linkPublicProfile(using: services, library: library) }
        }
    }

    @ViewBuilder private func archiveSections(_ pilot: Pilot, points: [LapTrendPoint]) -> some View {
        let source = pilot.reference.track.publicCatalogSource
        if let profile = loader.profile {
            if !points.isEmpty {
                Section("Лучшие круги по заездам") {
                    DataSourceNotice(source)
                    let intervals = filter.period.intervals(for: points.map(\.date))
                    let interval = filter.interval(in: intervals)
                    ProgressPeriodPicker(filter: $filter, intervals: intervals)
                    LapTrendChart(trend: LapTrend(points: points.filter { filter.includes($0.date, in: interval) }))
                }
            }
            let best = loader.history.archive.values.compactMap(\.bestLap).min()
            if profile.lapCount != nil || profile.heatCount != nil || best != nil {
                Section("Статистика за 3 месяца") {
                    DataSourceNotice(source)
                    if let laps = profile.lapCount { LabeledContent("Кругов", value: String(laps)) }
                    if let heats = profile.heatCount { LabeledContent("Заездов", value: String(heats)) }
                    if let best {
                        LabeledContent("Лучший круг в списке", value: ArchiveTime.formatted(best)).monospacedDigit()
                    }
                }
            }
        } else if let error = loader.error {
            LoadErrorView(message: error) { archiveRetry += 1 }
        } else {
            Section { LoadingRows("Загрузка результатов…", .fact, count: 3) }
        }
    }

    @ViewBuilder private func activitySections(_ pilot: ActivityBoxFavoritePilot) -> some View {
        if let initial, initial.kind == .ranking {
            Section("Рекорд клуба") {
                DataSourceNotice(.activityBoxRanking)
                factRows(initial.facts)
            }
        }
        if let details {
            if details.kind == .directory, !details.facts.isEmpty {
                Section("Статистика в клубе") {
                    DataSourceNotice(sources: details.sources)
                    factRows(details.facts)
                }
            }
            let periods = details.periodResults.isEmpty ? initial?.periodResults ?? [] : details.periodResults
            if !periods.isEmpty {
                Section("Рекорды по периодам") {
                    DataSourceNotice(.activityBoxRanking)
                    factRows(periods)
                }
            }
        } else if let message {
            if archive == nil {
                Text(message).foregroundStyle(.secondary)
                NavigationLink(String(localized: "Искать по заездам")) {
                    AnyView(ActivityBoxPilotDirectoryView(track: pilot.track, initialSearch: pilot.name, raceStart: raceStart))
                }
                Button("Обновить") { retry += 1 }
            }
        } else {
            Section { LoadingRows("Загрузка карточки…", .fact, count: 3) }
        }
    }

    private var identifiers: some View {
        Section {
            if let box { LabeledContent("ID в клубе", value: box.id).textSelection(.enabled) }
            if let archive {
                let reference = archive.reference
                LabeledContent("ID в архиве", value: String(reference.id))
                if let nickname = archive.nickname, nickname != subtitle, nickname != name {
                    LabeledContent("Никнейм", value: nickname)
                }
                if onSelect == nil, !library.hasActivityBoxSession(on: reference.track) {
                    let me = library.isMe(reference)
                    Button {
                        library.toggleMe(archive)
                        if !me { onMarkedAsMe?() }
                    } label: {
                        Label(me ? String(localized: "Убрать отметку «Это я»") : String(localized: "Это я"),
                              systemImage: me ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                    }
                }
                if let url = services.pilots.profileURL(reference, period: .fortnight) { Link("Открыть на сайте", destination: url) }
            }
        }
    }

    private func factRows(_ facts: [ResultFact]) -> some View {
        ForEach(facts) { fact in
            LabeledContent(fact.localizedLabel, value: fact.localizedValue).monospacedDigit()
        }
    }

    private func loadActivityBox(_ pilot: ActivityBoxFavoritePilot) async {
        message = nil
        do {
            let result = try await PilotCardDetails.load(pilot, using: services.activityBoxAccounts)
            try Task.checkCancellation()
            switch result {
            case .ready(let details): loaded = details
            case .unavailable(let reason): message = reason
            }
        } catch {
            if !Task.isCancelled { message = String(localized: "Не удалось загрузить каталог пилотов.") }
        }
    }
}

private struct PilotHistorySection: View {
    let archive: Pilot?
    let box: ActivityBoxFavoritePilot?
    let loader: PilotArchiveLoader
    let entries: [PilotHistory.Entry]
    let isPersonal: Bool
    let hasDetails: Bool
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @State private var request: UUID?

    var body: some View {
        if let track = archive?.reference.track ?? box?.track, loader.profile != nil || !entries.isEmpty || hasDetails {
            Section(isPersonal ? String(localized: "Мои заезды") : String(localized: "Заезды")) {
                if archive != nil { controls }
                if entries.isEmpty && !loader.searching {
                    Text("В опубликованном списке пока нет заездов.").foregroundStyle(.secondary)
                }
                let scale = LapTimeScale(entries.compactMap(\.bestLap))
                ForEach(entries) { entry in
                    row(entry, track: track, scale: scale)
                }
            }
            .task(id: request) {
                guard request != nil, let archive else { return }
                await loader.expand(archive, services: services, library: library)
                if !Task.isCancelled { request = nil }
            }
        }
    }

    @ViewBuilder private func row(_ entry: PilotHistory.Entry, track: RaceTrack, scale: LapTimeScale) -> some View {
        if let race = entry.race {
            let source: DataSource = entry.victory ? .activityBoxHistory : .activityBoxProtocol
            let label = entry.victory ? String(localized: "Победа в вашем заезде") : String(localized: "Ваш общий заезд")
            let item = RaceListItem.personal(race, on: track, showsPersonalResult: false)
            VStack(alignment: .leading) {
                DataSourceNotice(sources: entry.heat == nil ? [source] : [source, track.publicCatalogSource])
                RaceLink(item: RaceListItem(destination: item.destination, details: item.details + [label],
                                            bestLap: entry.bestLap.map(ArchiveTime.formatted)), scale: scale)
            }
        } else if let heat = entry.heat {
            let date = entry.date.map { $0.formatted(ArchiveTime.displayDate) + " · " + $0.formatted(ArchiveTime.displayClock) }
            VStack(alignment: .leading) {
                DataSourceNotice(track.publicCatalogSource)
                RaceLink(item: .archived(heat, on: track, description: date ?? "\(heat.date) · \(heat.time)", bestLap: entry.bestLap), scale: scale)
            }
        }
        if let kart = entry.kart, kart.kind == .kart {
            NavigationLink { KartDestination.archive(kart).screen } label: {
                Text("Карт №\(kart.id)").font(.subheadline)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if !entries.isEmpty { LabeledContent("Заездов в списке", value: String(entries.count)) }
        if loader.searching {
            LoadingIndicator("Поиск в архиве по датам…")
            if request != nil { Button("Остановить поиск") { request = nil } }
        } else if loader.history.hasMore {
            if loader.incomplete { Text("Не удалось загрузить часть протоколов.").foregroundStyle(.secondary) }
            Button("Найти больше заездов") { request = UUID() }
        }
    }
}

struct PilotArchiveHistorySection: View {
    let pilot: Pilot
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @Environment(TabSnapshots.self) private var snapshots
    @State private var loader = PilotArchiveLoader()
    @State private var retry = 0

    var body: some View {
        Group {
            if let error = loader.error, loader.profile == nil {
                LoadErrorView(message: error) { retry += 1 }
            } else if loader.profile == nil {
                Section { LoadingRows("Загрузка заездов пилота…", .race) }
            } else {
                PilotHistorySection(archive: pilot, box: nil, loader: loader, entries: loader.history.entries(victories: [], appearances: []),
                                    isPersonal: true, hasDetails: false)
            }
        }
        .task(id: retry) { await loader.load(pilot, services: services, library: library, preview: true, snapshots: snapshots) }
    }
}

struct TimingProfileView: View {
    @Environment(\.demo) private var demo
    let reference: TimingProfileReference
    private let rankingPeriod: TimingPeriod
    private let rankingInsights: [KartPaceAdjustment.Insight]
    @AppStorage("experimentalKartInsights") private var showInsights = false
    @State private var insights: [KartPaceAdjustment.Insight] = []
    @Environment(\.appServices) private var services
    @State private var period: TimingPeriod
    @State private var profile: TimingProfile?
    @State private var error: String?
    @State private var retry = 0

    init(reference: TimingProfileReference, initialPeriod: TimingPeriod = .day, rankingInsights: [KartPaceAdjustment.Insight] = []) {
        self.reference = reference
        self.rankingPeriod = initialPeriod
        self.rankingInsights = rankingInsights
        _period = State(initialValue: initialPeriod)
    }

    var body: some View {
        List {
            TimingPeriodPicker(period: $period)
            if let profile {
                Section(demo.name(for: reference.track)) {
                    DataSourceNotice(reference.track.publicCatalogSource)
                    if let best = profile.bestLap {
                        LabeledContent("Лучший круг в списке", value: ArchiveTime.formatted(best)).monospacedDigit()
                    }
                    let sample = KartLapSample(results: profile.results)
                    if let average = sample.averageLap {
                        LabeledContent("Среднее по заездам", value: ArchiveTime.formatted(average)).monospacedDigit()
                        LabeledContent("Заездов в выборке", value: String(sample.heatCount))
                    }
                }
                if showInsights {
                    KartInsightSections(number: String(reference.id), groups: insights).id(period)
                }
                Section("Результаты карта") {
                    if profile.results.isEmpty { Text("Результатов пока нет").foregroundStyle(.secondary) }
                    let scale = LapTimeScale(profile.results.compactMap(\.lapTime))
                    ForEach(profile.results) { result in
                        RaceLink(item: .archived(result.heat, on: reference.track, description: result.displayDateAndTime,
                                                 bestLap: result.lapTime), scale: scale)
                        if let counterpart = result.counterpart, let name = result.counterpartName {
                            NavigationLink {
                                AnyView(PilotCardView(archive: Pilot(reference: counterpart, name: name)))
                            } label: { Text(name).font(.subheadline) }
                        }
                    }
                }
            } else if let error {
                LoadErrorView(message: error) { retry += 1 }
            } else {
                LoadingRows("Загрузка результатов…", .race)
            }
            if let url = services.pilots.profileURL(reference, period: period) { Link("Открыть на сайте", destination: url) }
        }
        .navigationTitle(String(localized: "Карт №\(reference.id)"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: LoadID(period: period, retry: retry)) { [period] in
            profile = nil
            insights = []
            error = nil
            do {
                let value = try await services.pilots.profile(reference, period: period)
                try Task.checkCancellation()
                profile = value
                if showInsights {
                    if period == rankingPeriod, !rankingInsights.isEmpty {
                        insights = rankingInsights
                    } else {
                        let updated = await Task.detached(priority: .userInitiated) { [reference] in
                            KartRankingMerge.profileInsights(value, for: reference, period: period)
                        }.value
                        try Task.checkCancellation()
                        insights = updated
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private struct LoadID: Equatable {
        let period: TimingPeriod
        let retry: Int
    }
}
