import SwiftUI

struct TimingProfileView: View {
    let reference: TimingProfileReference
    private let knownPilot: Pilot?
    private let isPersonalProfile: Bool
    private let onMarkedAsMe: (() -> Void)?
    private let onSelectPilot: ((Pilot) -> Void)?
    private let onUnavailable: (() -> Void)?
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @State private var progressFilter = ProgressFilter()
    @State private var period: TimingPeriod
    @State private var profile: TimingProfile?
    @State private var error: String?
    @State private var retry = 0

    init(reference: TimingProfileReference, initialPeriod: TimingPeriod = .day, knownPilot: Pilot? = nil,
         isPersonalProfile: Bool = false, onMarkedAsMe: (() -> Void)? = nil,
         onSelectPilot: ((Pilot) -> Void)? = nil, onUnavailable: (() -> Void)? = nil) {
        self.reference = reference
        self.knownPilot = knownPilot
        self.isPersonalProfile = isPersonalProfile
        self.onMarkedAsMe = onMarkedAsMe
        self.onSelectPilot = onSelectPilot
        self.onUnavailable = onUnavailable
        _period = State(initialValue: initialPeriod)
    }

    var body: some View {
        List {
            if reference.kind == .kart {
                TimingPeriodPicker(period: $period)
            }

            if let profile {
                if reference.kind == .driver, isPersonalProfile {
                    let pilot = presentedPilot
                    ProfileHeader(name: pilot.displayName, subtitle: pilot.nickname == pilot.displayName ? nil : pilot.nickname) { size in
                        ActivityBoxPortrait(pilot: library.activityBoxPilot(for: reference), size: size,
                                            fallbackName: pilot.displayName, allowsPreview: true)
                    }
                } else if reference.kind == .driver {
                    pilotActions(presentedPilot)
                }
                profileSections(profile)
                if reference.kind == .driver, isPersonalProfile { pilotActions(presentedPilot) }
            } else if let error {
                LoadErrorView(message: error) { retry += 1 }
            } else {
                LoadingIndicator("Загрузка результатов…")
            }

            Section {
                Link(String(localized: "Открыть на сайте"), destination: services.pilots.profileURL(reference, period: period))
            }
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: LoadID(period: period, retry: retry)) {
            await load(period: period)
        }
    }

    private var navigationTitle: String {
        if isPersonalProfile { return String(localized: "Профиль") }
        return reference.kind == .driver ? presentedPilot.displayName : String(localized: "Карт №\(reference.id)")
    }

    private var presentedPilot: Pilot {
        let saved = library.isMe(reference) ? library.myProfile(on: reference.track) :
            library.favorites.first { $0.reference == reference }
        if let knownPilot, knownPilot.nickname != nil { return knownPilot }
        if let saved, saved.nickname != nil { return saved }
        return Pilot(reference: reference, name: profile?.name ?? knownPilot?.name ?? saved?.name)
    }

    @ViewBuilder private func profileSections(_ profile: TimingProfile) -> some View {
        if reference.kind == .driver {
            let points = profile.results.compactMap { result -> LapTrendPoint? in
                guard let date = result.date else { return nil }
                return LapTrendPoint(id: String(result.id), title: result.heat.name, date: date, milliseconds: result.lapTime)
            }
            if !points.isEmpty {
                Section("Лучшие круги по заездам") {
                    DataSourceNotice(reference.track.publicCatalogSource)
                    let intervals = progressFilter.period.intervals(for: points.map(\.date))
                    let interval = progressFilter.interval(in: intervals)
                    ProgressPeriodPicker(filter: $progressFilter, intervals: intervals)
                    LapTrendChart(trend: LapTrend(points: points.filter { progressFilter.includes($0.date, in: interval) }))
                }
            }
        }
        Section(reference.kind == .driver ? String(localized: "Статистика за 3 месяца") : reference.track.name) {
            DataSourceNotice(reference.track.publicCatalogSource)
            if let laps = profile.lapCount { LabeledContent("Кругов", value: String(laps)) }
            if let heats = profile.heatCount { LabeledContent("Заездов", value: String(heats)) }
            if let best = profile.bestLap {
                LabeledContent("Лучший круг в списке", value: ArchiveTime.formatted(best))
                    .monospacedDigit()
            }
            if reference.kind == .kart {
                let sample = KartLapSample(results: profile.results)
                if let average = sample.averageLap {
                    LabeledContent("Среднее по заездам", value: ArchiveTime.formatted(average))
                        .monospacedDigit()
                    LabeledContent("Заездов в выборке", value: String(sample.heatCount))
                }
            }
        }

        let archiveTitle = reference.kind == .driver ? String(localized: "Заезды в источнике") : String(localized: "Результаты карта")
        Section(isPersonalProfile ? String(localized: "Мои заезды") : archiveTitle) {
            if profile.results.isEmpty {
                Text("Результатов пока нет")
                    .foregroundStyle(.secondary)
            }
            ForEach(profile.results) { result in
                RaceLink(item: .archived(result.heat, on: reference.track, description: result.displayDateAndTime, bestLap: result.lapTime))
                if let counterpart = result.counterpart, let name = result.counterpartName {
                    NavigationLink {
                        if counterpart.kind == .driver {
                            AnyView(PilotCardView(archive: Pilot(reference: counterpart, name: name)))
                        } else {
                            KartDestination.archive(counterpart).screen
                        }
                    } label: {
                        Text(counterpart.kind == .kart ? String(localized: "Карт №\(name)") : name)
                            .font(.subheadline)
                    }
                }
            }
        }
    }

    private func pilotActions(_ pilot: Pilot) -> some View {
        let me = library.isMe(pilot.reference)
        return Section {
            if let linked = library.activityBoxPilot(for: pilot.reference) {
                if !isPersonalProfile {
                    PilotHeading(name: pilot.displayName, portrait: linked, portraitSize: 56, allowsPortraitPreview: true)
                }
                LabeledContent("ID Activity Box", value: linked.id).textSelection(.enabled)
            }
            LabeledContent("ID пилота", value: String(pilot.reference.id))
            if !isPersonalProfile, let nickname = pilot.nickname { LabeledContent("Никнейм", value: nickname) }
            if let onSelectPilot {
                Button("Связать этот профиль") { onSelectPilot(pilot) }
            } else if !library.hasActivityBoxSession(on: reference.track) {
                Button {
                    library.toggleMe(pilot)
                    if !me { onMarkedAsMe?() }
                } label: {
                    Label(me ? String(localized: "Убрать отметку «Это я»") : String(localized: "Это я"),
                          systemImage: me ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                }
            }
        }
    }

    private func load(period: TimingPeriod) async {
        guard !Task.isCancelled else { return }
        profile = nil
        error = nil
        do {
            let loaded = try await services.pilots.profile(reference, period: period)
            try Task.checkCancellation()
            profile = loaded
            if reference.kind == .driver {
                let pilot = presentedPilot
                library.updateName(pilot.displayName, for: reference, nickname: pilot.nickname)
                let results = loaded.results.compactMap { row -> PilotResultIndex.Result? in
                    guard row.counterpart?.kind == .kart else { return nil }
                    return PilotResultIndex.Result(name: loaded.name, date: row.date, kart: row.counterpartName,
                                                   lap: row.lapTime, reference: reference)
                }
                library.indexResults(on: reference.track, archive: results)
            }
        } catch {
            if !Task.isCancelled {
                self.error = error.localizedDescription
                onUnavailable?()
            }
        }
    }

    private struct LoadID: Equatable {
        let period: TimingPeriod
        let retry: Int
    }
}

struct PilotArchiveHistorySection: View {
    let pilot: Pilot
    @Environment(\.appServices) private var services
    @State private var profile: TimingProfile?
    @State private var error: String?
    @State private var retry = 0
    @State private var moreResults: [HeatSummary] = []
    @State private var scannedDays: Set<Date> = []
    @State private var search = 0
    @State private var searching = false
    @State private var searchError: String?

    var body: some View {
        Section("Заезды из публичного архива") {
            DataSourceNotice(pilot.reference.track.publicCatalogSource)
            if let profile {
                if let count = profile.heatCount { LabeledContent("Заездов за 3 месяца", value: String(count)) }
                let protocolCount = Set(profile.results.map(\.heat.id)).count + moreResults.count
                if protocolCount > 0 { LabeledContent("Протоколов в списке", value: String(protocolCount)) }
                if profile.results.isEmpty {
                    Text("В опубликованном списке пока нет заездов.").foregroundStyle(.secondary)
                }
                ForEach(profile.results) { result in
                    RaceLink(item: .archived(result.heat, on: pilot.reference.track, description: result.displayDateAndTime, bestLap: result.lapTime))
                }
                ForEach(moreResults) { heat in
                    RaceLink(item: .archived(heat, on: pilot.reference.track, description: "\(heat.date) · \(heat.time)"))
                }
                if searching {
                    LoadingIndicator("Поиск в архиве по датам…")
                } else if profile.activityDays.contains(where: { !scannedDays.contains($0) }) {
                    if let searchError { Text(searchError).font(.footnote).foregroundStyle(.secondary) }
                    Button("Найти больше заездов") { search += 1 }
                }
            } else if let error {
                LoadErrorView(message: error) { retry += 1 }
            } else {
                LoadingIndicator("Загрузка заездов пилота…")
            }
        }
        .task(id: retry) {
            do {
                let result = try await services.pilots.profile(pilot.reference, period: .day)
                try Task.checkCancellation()
                profile = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .task(id: search) {
            if search > 0 { await findMoreResults() }
        }
    }

    private func findMoreResults() async {
        guard let profile else { return }
        searching = true
        searchError = nil
        defer { searching = false }
        var seen = Set(profile.results.map(\.heat.id)).union(moreResults.map(\.id))
        for day in profile.activityDays where !scannedDays.contains(day) {
            do {
                let results = try await services.pilots.listedHeats(for: pilot.reference, on: day)
                try Task.checkCancellation()
                moreResults.append(contentsOf: results.filter { seen.insert($0.id).inserted })
                scannedDays.insert(day)
            } catch {
                if !Task.isCancelled { searchError = error.localizedDescription }
                return
            }
        }
    }
}
